dependencies(::Type{Agent}) = (:policy, :context, :provider, :authentication, :journal, :limits)

struct ToolRequest{A,F,R}
    session::Session
    operation::Symbol
    arguments::A
    call_id::Symbol
    reply::F
    run::R
end

struct PendingReply
    id::Symbol
end

struct RunWake end

struct ActionInbox
    events::Channel{Union{ActionResult,PendingReply,RunWake}}
    pending::Set{Symbol}
    waits::Lockable{Dict{UUID,Channel{String}},ReentrantLock}
end

ActionInbox() = ActionInbox(Channel{Union{ActionResult,PendingReply,RunWake}}(Inf), Set{Symbol}(), Lockable(Dict{UUID,Channel{String}}()))
Base.isempty(inbox::ActionInbox) = !isready(inbox.events)
Base.put!(inbox::ActionInbox, event) = put!(inbox.events, event)
receive!(inbox::ActionInbox, event::ActionResult) = (event,)
receive!(inbox::ActionInbox, event::PendingReply) = (push!(inbox.pending, event.id); ())
receive!(inbox::ActionInbox, ::RunWake) = ()

function Base.take!(inbox::ActionInbox)
    messages = (take!(inbox.events) for _ in Iterators.takewhile(_ -> isready(inbox.events), Iterators.repeated(inbox)))
    Tuple(Iterators.flatmap(event -> receive!(inbox, event), messages))
end

struct Reply
    inbox::ActionInbox
    id::Symbol
end

(reply::Reply)(value) = put!(reply.inbox, ActionResult(reply.id, value))

struct RunResult{T}
    run::Symbol
    session::Symbol
    status::Symbol
    response::T
    error::Union{Nothing,String}
end

isaction(::ActionResult{<:RunResult}) = true
nextactions(::FinalResponse, ::ActionResult{<:RunResult}) = (Infer(),)
settle!(inbox::ActionInbox, ::ActionResult) = inbox
settle!(inbox::ActionInbox, event::ActionResult{<:RunResult}) = (delete!(inbox.pending, event.id); inbox)

struct RunClock
    scheduled::UInt64
    started::Threads.Atomic{UInt64}
    finished::Threads.Atomic{UInt64}
end

RunClock() = RunClock(time_ns(), Threads.Atomic{UInt64}(0), Threads.Atomic{UInt64}(0))

struct RunState{C,J,U}
    id::Symbol
    input::Union{Event,Nothing}
    clock::RunClock
    control::C
    children::J
    checkpoint::RefValue{Session}
    account::U
    inbox::ActionInbox
    handoff::Threads.Atomic{Bool}
end

function RunState(origin, id, input, control, account)
    signals = (control..., Threads.Atomic{Bool}(true))
    RunState(id, input, RunClock(), signals, childruns(origin), Ref(initialsnapshot(origin)), account, actioninbox(origin), Threads.Atomic{Bool}(false))
end

struct Run{A,E,O,K,S}
    agent::A
    initial::Session
    emit::E
    observe::O
    skills::K
    state::S
end

struct RunHandle{S}
    state::S
    initial::Session
    queued::Bool
    task::Task
    events::Channel{Notice}
    result::Channel{RunResult}
end

function Base.getproperty(run::Union{Run,RunHandle}, name::Symbol)
    if hasfield(typeof(run), name)
        getfield(run, name)
    elseif name === :account && run isa Run
        run.state.account[]
    elseif name === :session && run isa RunHandle
        run.initial.id
    else
        getfield(run.state, name)
    end
end

Base.propertynames(run::Run) = (fieldnames(typeof(run))..., fieldnames(typeof(run.state))...)
Base.propertynames(handle::RunHandle) = (:session, fieldnames(typeof(handle))..., fieldnames(typeof(handle.state))...)

struct Restoration{S,J}
    source::S
    journal::J
end

Base.fetch(handle::RunHandle) = fetch(handle.task)
Base.wait(handle::RunHandle) = wait(handle.task)
Base.put!(target::Union{Run,RunHandle}, result::ActionResult) = put!(target.inbox, result)
function stop!(handle::RunHandle)
    last(handle.control)[] = false
    put!(handle.inbox, RunWake())
    lock(handle.inbox.waits) do waits
        foreach(channel -> isready(channel) || put!(channel, ""), values(waits))
    end
    foreach(stop!, lock(children -> Tuple(values(children)), handle.children))
    handle
end

handoff!(::Session) = ()
function handoff!(handle::RunHandle)
    handle.handoff[] = true
    put!(handle.inbox, RunWake())
    handle
end

isactive(run::Union{RunState,Run,RunHandle}) = all(signal -> signal[], run.control)
isqueued(previous) = previous !== nothing && !istaskdone(previous.task)
isrunning(run, session) = isactive(run) && run.agent.plugins.limits((; history=session.history, run.agent.settings.limits...))
iswaiting(run, session) = iswaiting(run.agent.plugins.policy, run, session, step(session.history))
iswaiting(policy, run, session, event) = false
iswaiting(::Policy, run, session, ::FinalResponse) = !isempty(run.inbox.pending) && isrunning(run, session) && !run.handoff[]

Base.IteratorSize(::Type{<:Run}) = Base.SizeUnknown()
Base.IteratorEltype(::Type{<:Run}) = Base.HasEltype()
Base.eltype(::Type{<:Run}) = Session
Base.isdone(::Run) = false
Base.isdone(run::Run, session::Session) = isempty(run.inbox) && !iswaiting(run, session) && planned(run, session) === ()
Base.iterate(run::Run) = runiteration(beginrun(run, run.input))
Base.iterate(run::Run, session::Session) = runiteration(receive(run, session, take!(run.inbox)))
runiteration(::Tuple{}) = nothing
runiteration(transition::Tuple{Session,Session}) = transition

receive(run, session, ::Tuple{}) = advance(run, session, planned(run, session))
function receive(run, session, events::Tuple{ActionResult,Vararg{ActionResult}})
    transition = commitstep(run, session, events)
    foreach(event -> settle!(run.inbox, event), events)
    transition
end

function planned(run, session)
    isrunning(run, session) ? planned(run, session, step(session.history)) : ()
end

planned(run, session, event) = run.agent.plugins.policy(session)
planned(run, session, ::FinalResponse) = run.handoff[] ? () : run.agent.plugins.policy(session)

beginrun(run, input::Event) = commitstep(run, run.initial, (input,))
beginrun(run, ::Nothing) = (run.initial, run.initial)
function advance(run, session, ::Tuple{})
    if iswaiting(run, session)
        wait(run.inbox.events)
        receive(run, session, take!(run.inbox))
    else
        ()
    end
end

@nospecializeinfer function advance(run, session, @nospecialize(actions::Tuple{Action,Vararg{Action}}))
    commitstep(run, session, ntuple(index -> execute(run, session, actions[index]), length(actions)))
end

@nospecializeinfer function publish(run, session, kind, @nospecialize(value))
    notice = Notice(session.id, run.id, kind, value)
    lognotice(logging(run.agent), notice)
    run.emit(notice)
end

@nospecializeinfer function commitstep(run, session, @nospecialize(events::Tuple{Event,Vararg{Event}}))
    commit = Commit(run.id, session, events)
    next = restore(commit)
    journal = run.agent.journal
    charge!(journal, run.account, recordedcost(run.agent.settings.prices, events))
    savecheckpoint(journal, commit, run.account)
    publish(run, next, commit)
    (next, next)
end

function publish(run, session, commit::Commit)
    publish(run, session, :commit, commit)
    publish(run, session, :usage, usage(run.agent, session.history))
    session
end

tracepoint(run, session, kind, fields=(;)) = rundiagnostic(logging(run.agent), session.id, run.id, kind, fields)
providerend(::Event) = :provider_finished
providerend(::Failure) = :provider_failed
modelfailure(error) = RunFailure(sprint(showerror, error))

execute(run, session, ::Infer) = inference(computer(run.agent), run, session)

function inferlocal(run, session, tools=toolcatalog(run.agent.capabilities))
    settings, plugins = run.agent.settings, run.agent.plugins
    model = settings.model
    fields = (; model=model.model, protocol=model.protocol, thinking=model.thinking)
    started = time_ns()
    tracepoint(run, session, :provider_started, fields)
    try
        headers = plugins.authentication(settings.authentication)
        conversation_id = last(run.account.path)
        directory = workdir(get(plugins, :shell, nothing))
        input = InferenceRequest(collect(Event, session.history), model, settings.system, tools, run.skills, headers, settings.options, resultbudget(settings), conversation_id, directory, settings.responses)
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

ToolResult(run::Run, call, value) = ToolResult(call.id, Output(run.agent.objects, value, resultbudget(run.agent.settings)))

function executetool(run, session, call, operation=perform)
    fields = (; call_id=call.id, tool=call.name)
    started = time_ns()
    tracepoint(run, session, :tool_started, fields)
    try
        invocation = parse(run.agent.capabilities[call.name], call.arguments)
        logger, sessionid, runid = logging(run.agent), session.id, run.id
        trace = (kind, extra) -> rundiagnostic(logger, sessionid, runid, kind, (; fields..., extra...))
        value = ScopedValues.with(TOOL_TRACE => trace) do
            decision = authorize(CONVERSATION[], run, call)
            decision === nothing ? operation(run, session, invocation, call.id) : decision
        end
        status, outcome = toolstatus(value, call)
        tracepoint(run, session, status, (; fields..., duration_ms=elapsedms(started), outcome...))
        ToolResult(run, call, value)
    catch error
        tracepoint(run, session, :tool_failed, (; fields..., duration_ms=elapsedms(started), failurefields(error, catch_backtrace())...))
        error isa InterruptException && rethrow()
        failure = ToolFailure(sprint(showerror, error; context=:limit => true), [string(frame.func, " at ", frame.file, ":", frame.line) for frame in stacktrace(catch_backtrace()) if !frame.from_c])
        ToolResult(run, call, failure)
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

perform(run, session, invocation::Invocation, call_id::Symbol) = compute(computer(run.agent), run, session, invocation, call_id)

function performlocal(run, session, invocation, call_id)
    reply = replyto(run.inbox, call_id)
    request = ToolRequest(session, invocation.operation, invocation.arguments, call_id, reply, run)
    realize(run, invocation.callback(request), reply)
end

realize(run, value, reply) = value
replyto(inbox, id::Symbol) = Reply(inbox, id)

function register!(children, reply::Reply, child::RunHandle)
    put!(reply.inbox, PendingReply(reply.id))
    lock(children) do entries
        entries[child.id] = child
    end
    child
end

function realize(run, intent::SpawnIntent, reply)
    submit(run.agent, intent.session, intent.input; id=intent.id, control=run.control, observe=run.observe, account=Ref(branch(run.account)), onresult=reply,
        register=child -> register!(run.children, reply, child), driver=childdriver(computer(run.agent), run.agent))
    (; run=string(intent.id), session=string(intent.session.id))
end

function realize(run, intent::ResultIntent, reply)
    child = lock(children -> children[intent.id], run.children)
    fetch(child.result)
end

runresult(state, session::Session) = runresult(state, session.id, step(session.history))
runresult(state, id, event::FinalResponse) = RunResult(state.id, id, isactive(state) ? :complete : :stopped, event.content, nothing)
runresult(state, id, ::Union{Event,Nothing}) = RunResult(state.id, id, :stopped, nothing, nothing)
runresult(state, id, event::Failure) = RunResult(state.id, id, :failed, nothing, eventtext(event))
runend(::Union{Event,Nothing}) = :complete
runend(::Failure) = :provider_error

realize(run, ::StatusIntent, reply) = lock(children -> Tuple((; run=string(id), done=istaskdone(handle.task)) for (id, handle) in children), run.children)

function drive(run::Run)
    for next in run
        run.checkpoint[] = next
    end
    run.checkpoint[]
end

function execute(driver, state::RunState, agent, source, emit, observe)
    (; id, checkpoint, account, clock) = state
    previous = previoushandle(unwrap(source))
    logger, sessionid = logging(agent), checkpoint[].id
    if isqueued(previous)
        rundiagnostic(logger, sessionid, id, :run_waiting, (; predecessor=previous.id))
    end
    session = initialsession(source, account, agent.settings.prices)
    isassigned(account) || (account[] = costaccount(agent.journal))
    checkpoint[] = session
    clock.started[] = time_ns()
    rundiagnostic(logger, sessionid, id, :run_active, (; queued_ms=elapsedms(clock.scheduled),
        predecessor=previous === nothing ? nothing : previous.id, predecessor_failed=previous !== nothing && istaskfailed(previous.task)))
    run = Run(agent, session, emit, observe, skills(agent), state)
    publish(run, session, :account, run.account)
    current = driver(run)
    outcome = isactive(state) ? runend(step(current.history)) : :stopped
    tracepoint(run, current, :run_ended, (; outcome, duration_ms=elapsedms(clock.scheduled)))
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

function submit(agent::Agent, source, input::Union{Event,Nothing}=nothing; id::Symbol=gensym(:run), control=(), observe=identity, account=accountref(unwrap(source)), onresult=identity, register=identity, driver=drive)
    origin = unwrap(source)
    events = Channel{Notice}(Inf)
    result = Channel{RunResult}(1)
    state = RunState(origin, id, input, control, account)
    initial = state.checkpoint[]
    emit = notice -> (observe(notice); put!(events, notice))
    complete = outcome -> (onresult(outcome); put!(result, outcome))
    ready = Base.Event()
    queued = isqueued(previoushandle(origin))
    task = Threads.@spawn begin
        wait(ready)
        session = try
            invokelatest(execute, driver, state, agent, source, emit, observe)
        catch error
            backtrace = catch_backtrace()
            exception = failurefields(error, backtrace)
            rundiagnostic(logging(agent), initial.id, id, :run_failed, (; duration_ms=elapsedms(state.clock.scheduled), exception...))
            report!(RUN_INCIDENTS[], :runner, :run, error, backtrace)
            failure = modelfailure(error)
            invokelatest(complete, runresult(state, initial.id, failure))
            invokelatest(emit, Notice(initial.id, id, :failed, failure.message))
            rethrow()
        finally
            state.clock.finished[] = time_ns()
        end
        invokelatest(complete, runresult(state, session))
        session
    end
    bind(events, task)
    bind(result, task)
    handle = RunHandle(state, initial, queued, task, events, result)
    register(handle)
    handoff!(origin)
    notice = Notice(handle.session, id, :started, handle)
    invokelatest(lognotice, logging(agent), notice)
    emit(notice)
    notify(ready)
    handle
end
