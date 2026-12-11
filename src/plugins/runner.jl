runrequirements() = (:policy, :context, :provider, :authentication, :journal, :limits)

struct ToolRequest{A,F,R}
    session::Session
    operation::Symbol
    arguments::A
    call_id::Symbol
    reply::F
    run::R
end

struct ActionInbox
    pending::Lockable{Vector{ActionResult},ReentrantLock}
end

ActionInbox() = ActionInbox(Lockable(ActionResult[]))
Base.isempty(inbox::ActionInbox) = lock(isempty, inbox.pending)
Base.put!(inbox::ActionInbox, result::ActionResult) = (lock(events -> push!(events, result), inbox.pending); result)
Base.take!(inbox::ActionInbox) = lock(inbox.pending) do events
    results = Tuple(events)
    empty!(events)
    results
end

struct RunResult{T}
    run::Symbol
    session::Symbol
    status::Symbol
    response::T
    error::Union{Nothing,String}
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
    inbox::ActionInbox
end

struct RunClock
    scheduled::UInt64
    started::Threads.Atomic{UInt64}
    finished::Threads.Atomic{UInt64}
end

RunClock() = RunClock(time_ns(), Threads.Atomic{UInt64}(0), Threads.Atomic{UInt64}(0))

struct RunHandle{C,J,U}
    session::Symbol
    id::Symbol
    initial::Session
    input::Union{Event,Nothing}
    queued::Bool
    clock::RunClock
    task::Task
    events::Channel{Notice}
    control::C
    children::J
    checkpoint::RefValue{Session}
    account::U
    inbox::ActionInbox
    result::Channel{RunResult}
end

struct Restoration{S,J}
    source::S
    journal::J
end

Base.fetch(handle::RunHandle) = fetch(handle.task)
Base.wait(handle::RunHandle) = wait(handle.task)
Base.put!(target::Union{Run,RunHandle}, result::ActionResult) = put!(target.inbox, result)
stop!(handle::RunHandle) = (last(handle.control)[] = false)

Base.IteratorSize(::Type{<:Run}) = Base.SizeUnknown()
Base.IteratorEltype(::Type{<:Run}) = Base.HasEltype()
Base.eltype(::Type{<:Run}) = Session
Base.isdone(::Run) = false
Base.isdone(run::Run, session::Session) = isempty(run.inbox) && planned(run, session) === ()
Base.iterate(run::Run) = runiteration(beginrun(run, run.input))
Base.iterate(run::Run, session::Session) = runiteration(receive(run, session, take!(run.inbox)))
runiteration(::Tuple{}) = nothing
runiteration(transition::Tuple{Session,Session}) = transition

receive(run, session, ::Tuple{}) = advance(run, session, planned(run, session))
receive(run, session, events::Tuple{ActionResult,Vararg{ActionResult}}) = commitstep(run, session, events)

function planned(run, session)
    allowed = all(signal[] for signal in run.control) && run.agent.plugins.limits((; history=session.history, run.agent.settings.limits...))
    allowed ? run.agent.plugins.policy(session) : ()
end

beginrun(run, input::Event) = commitstep(run, run.initial, (input,))
beginrun(run, ::Nothing) = (run.initial, run.initial)
advance(run, session, ::Tuple{}) = ()
@nospecializeinfer function advance(run, session, @nospecialize(actions::Tuple{Action,Vararg{Action}}))
    commitstep(run, session, ntuple(index -> execute(run, session, actions[index]), length(actions)))
end

@nospecializeinfer function publish(run, session, kind, @nospecialize(value))
    notice = Notice(session.id, run.id, kind, value)
    run.agent.plugins.logging(notice)
    run.emit(notice)
end

@nospecializeinfer function commitstep(run, session, @nospecialize(events::Tuple{Event,Vararg{Event}}))
    commit = Commit(run.id, session, events)
    next = restore(commit)
    journal = run.agent.journal
    charge!(journal, run.account, recordedcost(run.agent.settings.prices, events))
    savecheckpoint(journal, commit, run.account)
    publish(run, next, :commit, commit)
    publish(run, next, :usage, run.agent.plugins.usage((; history=next.history, prices=run.agent.settings.prices)))
    (next, next)
end

tracepoint(run, session, kind, fields=(;)) = rundiagnostic(run.agent.plugins.logging, session.id, run.id, kind, fields)
providerend(::Event) = :provider_finished
providerend(::Failure) = :provider_failed
modelfailure(error) = RunFailure(sprint(showerror, error))

function execute(run, session, ::Infer)
    settings, plugins = run.agent.settings, run.agent.plugins
    model = settings.model
    fields = (; model=model.model, protocol=model.protocol, thinking=model.thinking)
    started = time_ns()
    tracepoint(run, session, :provider_started, fields)
    try
        headers = plugins.authentication(settings.authentication)
        conversation_id = last(run.account.path)
        directory = workdir(get(plugins, :shell, nothing))
        input = InferenceRequest(collect(Event, session.history), model, settings.system, toolcatalog(run.agent.capabilities), run.skills, headers, settings.options, resultbudget(settings), conversation_id, directory, settings.responses)
        request = run.agent.context(input)
        received = false
        requested_at = time()
        trace = (status, code) -> tracepoint(run, session, :provider_rejected, (; status, code))
        assets = assetsource(get(plugins, :assets, nothing))
        response = ScopedValues.with(RESPONSE_TRACE => trace, ASSET_SOURCE => assets) do
            plugins.provider(request, delta -> begin
                if !received
                    received = true
                    tracepoint(run, session, :provider_first_delta, (; duration_ms=elapsedms(started), kind=delta.kind))
                end
                publish(run, session, :delta, delta)
            end)
        end
        tracepoint(run, session, providerend(response), (; duration_ms=elapsedms(started), result_type=string(nameof(typeof(response)))))
        settings.prices === nothing ? priced(response, model, get(settings, :pricing, nothing), requested_at) : response
    catch error
        backtrace = catch_backtrace()
        tracepoint(run, session, :provider_failed, (; duration_ms=elapsedms(started), failurefields(error, backtrace)...))
        error isa InterruptException && rethrow()
        error isa Union{MethodError,UndefVarError,TypeError,BoundsError} && report!(RUN_INCIDENTS[], :runner, :inference, error, backtrace)
        modelfailure(error)
    end
end

@nospecializeinfer function execute(run, session, @nospecialize(action::ExecuteTools))
    pending = Task[]
    calls = action.calls
    tasks = Vector{Task}(undef, length(calls))
    for index in eachindex(tasks)
        call = calls[index]
        tasks[index] = execute!(pending, get(run.agent.capabilities, call.name, UnknownCapability(call.name)), run, session, call)
    end
    ToolsCompleted(ntuple(index -> fetch(tasks[index]), length(tasks)))
end

execute!(pending, capability::Capability, run, session, call) = execute!(pending, execution(capability), run, session, call)
execute!(pending, capability::UnknownCapability, run, session, call) = submit(run.agent.scheduler, Job(executetool, run, session, call))

function execute!(pending, ::ParallelTools, run, session, call)
    task = submit(run.agent.scheduler, Job(executetool, run, session, call))
    push!(pending, task)
    task
end

function execute!(pending, ::SequentialTools, run, session, call)
    task = submit(run.agent.scheduler, Job(executetool, run, session, call; after=pending))
    empty!(pending)
    wait(task)
    task
end

function executetool(run, session, call, operation=perform)
    fields = (; call_id=call.id, tool=call.name)
    started = time_ns()
    tracepoint(run, session, :tool_started, fields)
    try
        invocation = parse(run.agent.capabilities[call.name], call.arguments)
        logging, sessionid, runid = run.agent.plugins.logging, session.id, run.id
        trace = (kind, extra) -> rundiagnostic(logging, sessionid, runid, kind, (; fields..., extra...))
        value = ScopedValues.with(TOOL_TRACE => trace) do
            operation(run, session, invocation, call.id)
        end
        status, outcome = toolstatus(value, call)
        tracepoint(run, session, status, (; fields..., duration_ms=elapsedms(started), outcome...))
        ToolResult(call.id, Output(run.agent.objects, value, resultbudget(run.agent.settings)))
    catch error
        tracepoint(run, session, :tool_failed, (; fields..., duration_ms=elapsedms(started), failurefields(error, catch_backtrace())...))
        error isa InterruptException && rethrow()
        failure = ToolFailure(sprint(showerror, error; context=:limit => true), [string(frame.func, " at ", frame.file, ":", frame.line) for frame in stacktrace(catch_backtrace()) if !frame.from_c])
        ToolResult(call.id, Output(run.agent.objects, failure, resultbudget(run.agent.settings)))
    end
end

toolstatus(value, call) = (:tool_finished, (;))
toolstatus(value::Output, call) = toolstatus(value.preview, call)
toolstatus(value::Output{Object{ToolFailure}}, call) = (:tool_failed, (; ref=string(value.object)))
toolstatus(value::ToolFailure, call) = (:tool_failed, (; error=value.error))
function toolstatus(value::NamedTuple, call)
    failed = haskey(value, :error)
    details = failed && call.name === :shell && get(value, :exitcode, nothing) isa Integer ? (; value.exitcode, signal=get(value, :signal, 0)) : (;)
    failed ? (:tool_failed, details) : (:tool_finished, details)
end

function perform(run, session, invocation::Invocation, call_id::Symbol)
    reply = replyto(run.inbox, call_id)
    request = ToolRequest(session, invocation.operation, invocation.arguments, call_id, reply, run)
    realize(run, invocation.callback(request), reply)
end

realize(run, value, reply) = value
replyto(inbox, id::Symbol) = value -> put!(inbox, ActionResult(id, value))

function realize(run, intent::SpawnIntent, reply)
    child = submit(run.agent, intent.session, intent.input; id=intent.id, control=run.control, observe=run.observe, account=Ref(branch(run.account)), onresult=reply)
    lock(run.children) do children
        children[intent.id] = child
    end
    (; run=string(intent.id), session=string(intent.session.id))
end

function realize(run, intent::ResultIntent, reply)
    child = lock(children -> children[intent.id], run.children)
    fetch(child.result)
end

runresult(id, session) = runresult(id, session.id, step(session.history))
runresult(id, session, ::Union{Event,Nothing}) = RunResult(id, session, :stopped, nothing, nothing)
runresult(id, session, event::FinalResponse) = RunResult(id, session, :complete, event.content, nothing)
runresult(id, session, event::Failure) = RunResult(id, session, :failed, nothing, eventtext(event))
runend(::Union{Event,Nothing}) = :complete
runend(::Failure) = :provider_error

realize(run, ::StatusIntent, reply) = lock(children -> Tuple((; run=string(id), done=istaskdone(handle.task)) for (id, handle) in children), run.children)

function drive(agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock)
    scheduled = clock.scheduled
    previous = previoushandle(unwrap(source))
    logging, sessionid = agent.plugins.logging, checkpoint[].id
    if previous !== nothing && !istaskdone(previous.task)
        rundiagnostic(logging, sessionid, id, :run_waiting, (; predecessor=previous.id))
    end
    session = initialsession(source, account, agent.settings.prices)
    isassigned(account) || (account[] = costaccount(agent.plugins.journal))
    checkpoint[] = session
    clock.started[] = time_ns()
    rundiagnostic(logging, sessionid, id, :run_active, (; queued_ms=elapsedms(scheduled),
        predecessor=previous === nothing ? nothing : previous.id, predecessor_failed=previous !== nothing && istaskfailed(previous.task)))
    run = Run(agent, session, input, id, emit, observe, control, agent.plugins.skills(agent.settings.skills), children, account[], inbox)
    publish(run, session, :account, run.account)
    for next in run
        checkpoint[] = next
    end
    current = checkpoint[]
    outcome = all(signal[] for signal in control) ? runend(step(current.history)) : :stopped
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

unwrap(source) = source
unwrap(restoration::Restoration) = unwrap(restoration.source)

initialsnapshot(session::Session) = session
initialsnapshot(handle::RunHandle) = handle.initial
previoushandle(::Session) = nothing
previoushandle(handle::RunHandle) = handle

childruns(::Session) = Lockable(Dict{Symbol,RunHandle}())
childruns(handle::RunHandle) = handle.children

accountref(::Session) = Ref{CostAccount{USD}}()
accountref(handle::RunHandle) = handle.account

actioninbox(::Session) = ActionInbox()
actioninbox(handle::RunHandle) = handle.inbox

function submit(agent::Agent, source, input::Union{Event,Nothing}=nothing; id::Symbol=gensym(:run), control=(), observe=identity, account=accountref(unwrap(source)), onresult=identity)
    origin = unwrap(source)
    events = Channel{Notice}(Inf)
    result = Channel{RunResult}(1)
    signals = (control..., Threads.Atomic{Bool}(true))
    children = childruns(origin)
    inbox = actioninbox(origin)
    emit = notice -> (observe(notice); put!(events, notice))
    complete = outcome -> (onresult(outcome); put!(result, outcome))
    ready = Base.Event()
    initial = initialsnapshot(origin)
    checkpoint = Ref(initial)
    clock = RunClock()
    previous = previoushandle(origin)
    queued = previous !== nothing && !istaskdone(previous.task)
    task = Threads.@spawn begin
        wait(ready)
        session = try
            invokelatest(drive, agent, source, input, id, emit, observe, signals, children, checkpoint, account, inbox, clock)
        catch error
            backtrace = catch_backtrace()
            exception = failurefields(error, backtrace)
            rundiagnostic(agent.plugins.logging, initial.id, id, :run_failed, (; duration_ms=elapsedms(clock.scheduled), exception...))
            report!(RUN_INCIDENTS[], :runner, :run, error, backtrace)
            failure = modelfailure(error)
            invokelatest(complete, runresult(id, initial.id, failure))
            invokelatest(emit, Notice(initial.id, id, :failed, failure.message))
            rethrow()
        finally
            clock.finished[] = time_ns()
        end
        invokelatest(complete, runresult(id, session))
        session
    end
    bind(events, task)
    bind(result, task)
    handle = RunHandle(initial.id, id, initial, input, queued, clock, task, events, signals, children, checkpoint, account, inbox, result)
    notice = Notice(handle.session, id, :started, handle)
    invokelatest(agent.plugins.logging, notice)
    emit(notice)
    notify(ready)
    handle
end
