struct AgentSpec{P,S}
    plugins::P
    settings::S
end

struct Run{A,I,E,O,C,K,J,U}
    agent::A
    initial::Session
    input::I
    id::Symbol
    emit::E
    observe::O
    control::C
    skills::K
    children::J
    account::U
end

struct RunHandle{C,J,U}
    session::Symbol
    id::Symbol
    initial::Session
    input::Union{Event,Nothing}
    queued::Bool
    task::Task
    events::Channel{Notice}
    control::C
    children::J
    checkpoint::Base.RefValue{Session}
    account::U
end

struct Restoration{S,J}
    source::S
    journal::J
end

Base.fetch(handle::RunHandle) = fetch(handle.task)
Base.wait(handle::RunHandle) = wait(handle.task)
stop!(handle::RunHandle) = (last(handle.control)[] = false)

Base.IteratorSize(::Type{<:Run}) = Base.SizeUnknown()
Base.IteratorEltype(::Type{<:Run}) = Base.HasEltype()
Base.eltype(::Type{<:Run}) = Session
Base.isdone(::Run) = false
Base.isdone(run::Run, session::Session) = planned(run, session) === ()
Base.iterate(run::Run) = beginrun(run, run.input)
Base.iterate(run::Run, session::Session) = advance(run, session, planned(run, session))

function planned(run::Run, session::Session)
    allowed = all(signal[] for signal in run.control) && run.agent.plugins.limits((; history=session.history, run.agent.settings.limits...))
    allowed ? run.agent.plugins.policy(session) : ()
end

beginrun(run::Run, input::Event) = commitstep(run, run.initial, (input,))
beginrun(run::Run, ::Nothing) = (run.initial, run.initial)
advance(::Run, ::Session, ::Tuple{}) = nothing
advance(run::Run, session::Session, actions::Tuple{Action,Vararg{Action}}) = commitstep(run, session, map(action -> execute(run, session, action), actions))

function publish(run::Run, session::Session, kind::Symbol, value)
    notice = Notice(session.id, run.id, kind, value)
    run.agent.plugins.logging(notice)
    run.emit(notice)
end

function commitstep(run::Run, session::Session, events::Tuple{Event,Vararg{Event}})
    commit = Commit(run.id, session, events)
    next = restore(commit)
    journal = run.agent.plugins.journal
    # Inherited history is context, not a charge against this branch.
    charge!(journal, run.account, recordedcost(run.agent.settings.prices, events))
    savecheckpoint(journal, commit, run.account)
    publish(run, next, :commit, commit)
    publish(run, next, :usage, run.agent.plugins.usage((; history=next.history, prices=run.agent.settings.prices)))
    (next, next)
end

tracepoint(run::Run, session, kind, fields=(;)) = rundiagnostic(run.agent.plugins.logging, session.id, run.id, kind, fields)

function execute(run::Run, session::Session, ::Infer)
    settings, plugins = run.agent.settings, run.agent.plugins
    model = settings.model
    fields = (; model=model.model, protocol=model.protocol, thinking=model.thinking)
    started = time_ns()
    tracepoint(run, session, :provider_started, fields)
    try
        headers = plugins.authentication(settings.authentication)
        request = plugins.context((; history=session.history, model, system=settings.system, tools=toolcatalog(settings.tools), skills=run.skills, headers, options=settings.options, result_bytes=resultbudget(settings)))
        received = false
        trace = (status, code) -> tracepoint(run, session, :provider_rejected, (; status, code))
        assets = assetsource(get(plugins, :assets, nothing))
        response = Base.ScopedValues.with(RESPONSE_TRACE => trace, ASSET_SOURCE => assets) do
            plugins.provider(request, delta -> begin
                if !received
                    received = true
                    tracepoint(run, session, :provider_first_delta, (; duration_ms=elapsedms(started), kind=delta.kind))
                end
                publish(run, session, :delta, delta)
            end)
        end
        tracepoint(run, session, response isa ChatGPTFailure ? :provider_failed : :provider_finished,
            (; duration_ms=elapsedms(started), result_type=string(nameof(typeof(response)))))
        response
    catch error
        tracepoint(run, session, :provider_failed, (; duration_ms=elapsedms(started), failurefields(error, catch_backtrace())...))
        rethrow()
    end
end

function execute(run::Run, session::Session, action::ExecuteTools)
    tasks = map(action.calls) do call
        Threads.@spawn executetool(run, session, call)
    end
    ToolsCompleted(fetch.(tasks))
end

function executetool(run, session, call)
    fields = (; call_id=call.id, tool=call.name)
    started = time_ns()
    tracepoint(run, session, :tool_started, fields)
    try
        invocation = run.agent.plugins.tools((; catalog=run.agent.settings.tools, call))
        logging, sessionid, runid = run.agent.plugins.logging, session.id, run.id
        trace = (kind, extra) -> rundiagnostic(logging, sessionid, runid, kind, (; fields..., extra...))
        value = Base.ScopedValues.with(TOOL_TRACE => trace) do
            perform(run, session, invocation, call.id)
        end
        failed = value isa NamedTuple && haskey(value, :error)
        outcome = failed && call.name === :shell && get(value, :exitcode, nothing) isa Integer ?
            (; exitcode=value.exitcode, signal=get(value, :signal, 0)) : (;)
        tracepoint(run, session, failed ? :tool_failed : :tool_finished, (; fields..., duration_ms=elapsedms(started), outcome...))
        ToolResult(call.id, value)
    catch error
        tracepoint(run, session, :tool_failed, (; fields..., duration_ms=elapsedms(started), failurefields(error, catch_backtrace())...))
        error isa InterruptException && rethrow()
        ToolResult(call.id, (; error=sprint(showerror, error)))
    end
end

function perform(run::Run, session::Session, invocation::Invocation{Role}, call_id=nothing) where Role
    request = (; session, invocation.operation, invocation.arguments, call_id, result_bytes=resultbudget(run.agent.settings))
    realize(run, getproperty(run.agent.plugins, Role)(request))
end

realize(::Run, value) = value

function realize(run::Run, intent::SpawnIntent)
    child = spawnrun(run.agent, intent.session, intent.input; id=intent.id, control=run.control, observe=run.observe, account=Ref(branch(run.account)))
    lock(run.children) do children
        children[intent.id] = child
    end
    (; run=string(intent.id), session=string(intent.session.id))
end

function realize(run::Run, intent::ResultIntent)
    child = lock(children -> children[intent.id], run.children)
    runresult(fetch(child))
end

runresult(session::Session) = runresult(session, get(session.history, lastindex(session.history), nothing))
runresult(session::Session, ::Union{Event,Nothing}) = (; session=string(session.id), response=nothing, status=:stopped, history=session.history)
runresult(session::Session, event::FinalResponse) = (; session=string(session.id), response=event.content)

realize(run::Run, ::StatusIntent) = lock(children -> Tuple((; run=string(id), done=istaskdone(handle.task)) for (id, handle) in children), run.children)

function drive(agent, source, input, id, emit, observe, control, children, checkpoint, account, scheduled)
    previous = previoushandle(source)
    logging, sessionid = agent.plugins.logging, checkpoint[].id
    if previous !== nothing && !istaskdone(previous.task)
        rundiagnostic(logging, sessionid, id, :run_waiting, (; predecessor=previous.id))
    end
    session = initialsession(source, account, agent.settings.prices)
    isassigned(account) || (account[] = costaccount(agent.plugins.journal))
    checkpoint[] = session
    rundiagnostic(logging, sessionid, id, :run_active, (; queued_ms=elapsedms(scheduled),
        predecessor=previous === nothing ? nothing : previous.id, predecessor_failed=previous !== nothing && istaskfailed(previous.task)))
    run = Run(agent, session, input, id, emit, observe, control, agent.plugins.skills(agent.settings.skills), children, account[])
    publish(run, session, :account, run.account)
    for next in run
        checkpoint[] = next
    end
    current = checkpoint[]
    outcome = !all(signal[] for signal in control) ? :stopped :
        get(current.history, length(current.history), nothing) isa ChatGPTFailure ? :provider_error : :complete
    tracepoint(run, current, :run_ended, (; outcome, duration_ms=elapsedms(scheduled)))
    publish(run, current, :finished, current)
    current
end

initialsession(session::Session) = session
function initialsession(handle::RunHandle)
    try
        fetch(handle)
    catch error
        error isa TaskFailedException || rethrow()
        handle.checkpoint[]
    end
end
initialsession(source, account, prices) = initialsession(source)
function initialsession(restoration::Restoration, account, prices)
    session = initialsession(restoration.source)
    record = journalcheckpoint(restoration.journal, session.id)
    restoreaccount!(account, restoration.journal, record, prices)
    restore(checkpoint(record))
end

initialsnapshot(session::Session) = session
initialsnapshot(handle::RunHandle) = handle.initial
initialsnapshot(restoration::Restoration) = initialsnapshot(restoration.source)
previoushandle(::Session) = nothing
previoushandle(handle::RunHandle) = handle
previoushandle(source::Restoration) = previoushandle(source.source)

childruns(::Session) = Base.Lockable(Dict{Symbol,RunHandle}())
childruns(handle::RunHandle) = handle.children
childruns(restoration::Restoration) = childruns(restoration.source)

accountref(::Session) = Ref{CostAccount{USD}}()
accountref(handle::RunHandle) = handle.account
accountref(restoration::Restoration) = accountref(restoration.source)

function spawnrun(agent::AgentSpec, source, input::Union{Event,Nothing}=nothing; id::Symbol=gensym(:run), control=(), observe=Returns(nothing), account=accountref(source))
    events = Channel{Notice}(Inf)
    signals = (control..., Threads.Atomic{Bool}(true))
    children = childruns(source)
    emit = notice -> (observe(notice); put!(events, notice))
    ready = Base.Event()
    initial = initialsnapshot(source)
    checkpoint = Ref(initial)
    scheduled = time_ns()
    previous = previoushandle(source)
    queued = previous !== nothing && !istaskdone(previous.task)
    task = Threads.@spawn begin
        wait(ready)
        try
            Base.invokelatest(drive, agent, source, input, id, emit, observe, signals, children, checkpoint, account, scheduled)
        catch error
            exception = failurefields(error, catch_backtrace())
            rundiagnostic(agent.plugins.logging, initial.id, id, :run_failed, (; duration_ms=elapsedms(scheduled), exception...))
            Base.invokelatest(emit, Notice(initial.id, id, :failed, "Run failed ($(exception.error_type))."))
            rethrow()
        end
    end
    bind(events, task)
    handle = RunHandle(initial.id, id, initial, input, queued, task, events, signals, children, checkpoint, account)
    notice = Notice(handle.session, id, :started, handle)
    Base.invokelatest(agent.plugins.logging, notice)
    emit(notice)
    notify(ready)
    handle
end

swarm(agent, requests::NamedTuple) = map(request -> spawnrun(agent, request.session, request.input; id=request.id), requests)
