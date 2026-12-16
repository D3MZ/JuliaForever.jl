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

struct RunHandle
    id::Symbol
    session::Symbol
    initial::Session
    input::Union{Event,Nothing}
    queued::Bool
    task::Task
    clock::RunClock
    control::Vector{Threads.Atomic{Bool}}
    children::Lockable{Dict{Symbol,RunHandle},ReentrantLock}
    checkpoint::RefValue{Session}
    account::RefValue{CostAccount{USD}}
    inbox::ActionInbox
    handoff::Threads.Atomic{Bool}
    events::Channel{Notice}
    result::Channel{RunResult}
end

lineage(session::Session) = session, false, Lockable(Dict{Symbol,RunHandle}()), ActionInbox()
lineage(handle::RunHandle) = handle.initial, !istaskdone(handle.task), handle.children, handle.inbox

function RunHandle(task, origin, id, input, control)
    initial, queued, children, inbox = lineage(origin)
    signals = push!(collect(Threads.Atomic{Bool}, control), Threads.Atomic{Bool}(true))
    RunHandle(id, initial.id, initial, input, queued, task, RunClock(), signals, children, Ref(initial),
        Ref{CostAccount{USD}}(), inbox, Threads.Atomic{Bool}(false), Channel{Notice}(Inf), Channel{RunResult}(1))
end

struct Run{A,O,K}
    agent::A
    initial::Session
    account::CostAccount{USD}
    handle::RunHandle
    observe::O
    skills::K
end

struct Restoration{S,J}
    source::S
    journal::J
end

Base.fetch(handle::RunHandle) = fetch(handle.task)
Base.wait(handle::RunHandle) = wait(handle.task)
Base.put!(handle::RunHandle, result::ActionResult) = put!(handle.inbox, result)
Base.put!(run::Run, result::ActionResult) = put!(run.handle, result)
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

isactive(handle::RunHandle) = all(getindex, handle.control)
isactive(run::Run) = isactive(run.handle)

struct AwaitReply end

function plan(run, session)
    agent = run.agent
    permitted = isactive(run) && agent.plugins.limits((; history=session.history, agent.settings.limits...))
    permitted ? plan(step(session.history), agent.plugins.policy, session, run.handle) : ()
end

plan(event, policy, session, handle) = actions(policy, session, event)
plan(event::FinalResponse, policy, session, handle) = handle.handoff[] ? () : finish(actions(policy, session, event), policy, handle.inbox)
actions(policy, session, event) = policy(session)
actions(::Policy, session, event) = nextactions(event, session.history)
finish(actions, policy, inbox) = actions
finish(::Tuple{}, ::Policy, inbox) = isempty(inbox.pending) ? () : AwaitReply()

Base.IteratorSize(::Type{<:Run}) = Base.SizeUnknown()
Base.eltype(::Type{<:Run}) = Session
Base.isdone(::Run) = false
Base.isdone(run::Run, session::Session) = isempty(run.handle.inbox) && plan(run, session) === ()
Base.iterate(run::Run) = beginrun!(run, run.handle.input)
Base.iterate(run::Run, session::Session) = receive!(run, session, take!(run.handle.inbox))

beginrun!(run, input::Event) = commit!(run, run.initial, (input,))
beginrun!(run, ::Nothing) = (run.initial, run.initial)
receive!(run, session, ::Tuple{}) = advance!(run, session, plan(run, session))
function receive!(run, session, events::Tuple{ActionResult,Vararg{ActionResult}})
    transition = commit!(run, session, events)
    foreach(event -> settle!(run.handle.inbox, event), events)
    transition
end

advance!(run, session, ::Tuple{}) = nothing
function advance!(run, session, ::AwaitReply)
    wait(run.handle.inbox.events)
    iterate(run, session)
end

@nospecializeinfer function advance!(run, session, @nospecialize(actions::Tuple{Action,Vararg{Action}}))
    commit!(run, session, ntuple(index -> execute(run, session, actions[index]), length(actions)))
end

function emit!(handle::RunHandle, observe, notice)
    observe(notice)
    put!(handle.events, notice)
end

@nospecializeinfer function publish!(run::Run, session, kind, @nospecialize(value))
    notice = Notice(session.id, run.handle.id, kind, value)
    lognotice(logging(run.agent), notice)
    emit!(run.handle, run.observe, notice)
end

@nospecializeinfer function commit!(run, session, @nospecialize(events::Tuple{Event,Vararg{Event}}))
    commit = Commit(run.handle.id, session, events)
    next = restore(commit)
    journal = run.agent.journal
    charge!(journal, run.account, recordedcost(run.agent.settings.prices, events))
    savecheckpoint(journal, commit, run.account)
    run.handle.checkpoint[] = next
    publish!(run, next, commit)
    (next, next)
end

function publish!(run::Run, session, commit::Commit)
    publish!(run, session, :commit, commit)
    publish!(run, session, :usage, usage(run.agent, session.history))
    session
end

tracepoint(run, session, kind, fields=(;)) = rundiagnostic(logging(run.agent), session.id, run.handle.id, kind, fields)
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
                publish!(run, session, :delta, delta)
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
        logger, sessionid, runid = logging(run.agent), session.id, run.handle.id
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
    if haskey(value, :error)
        details = call.name === :shell && get(value, :exitcode, nothing) isa Integer ? (; value.exitcode, signal=get(value, :signal, 0)) : (;)
        :tool_failed, details
    else
        :tool_finished, (;)
    end
end

perform(run, session, invocation::Invocation, call_id::Symbol) = compute(computer(run.agent), run, session, invocation, call_id)

function performlocal(run, session, invocation, call_id)
    reply = Reply(run.handle.inbox, call_id)
    request = ToolRequest(session, invocation.operation, invocation.arguments, call_id, reply, run)
    realize(run, invocation.callback(request), reply)
end

realize(run, value, reply) = value

function register!(children, reply::Reply, child::RunHandle)
    put!(reply.inbox, PendingReply(reply.id))
    lock(children) do entries
        entries[child.id] = child
    end
    child
end

function realize(run, intent::SpawnIntent, reply)
    handle = run.handle
    submit(run.agent, intent.session, intent.input; id=intent.id, control=handle.control, observe=run.observe, account=Ref(branch(run.account)), onresult=reply,
        register=child -> register!(handle.children, reply, child), driver=childdriver(computer(run.agent), run.agent))
    (; run=string(intent.id), session=string(intent.session.id))
end

function realize(run, intent::ResultIntent, reply)
    child = lock(children -> children[intent.id], run.handle.children)
    fetch(child.result)
end

runresult(handle, event::FinalResponse) = RunResult(handle.id, handle.session, isactive(handle) ? :complete : :stopped, event.content, nothing)
runresult(handle, ::Union{Event,Nothing}) = RunResult(handle.id, handle.session, :stopped, nothing, nothing)
runresult(handle, event::Failure) = RunResult(handle.id, handle.session, :failed, nothing, eventtext(event))
runend(::Union{Event,Nothing}) = :complete
runend(::Failure) = :provider_error

realize(run, ::StatusIntent, reply) = lock(children -> Tuple((; run=string(id), done=istaskdone(handle.task)) for (id, handle) in children), run.handle.children)

drive(run::Run) = foldl((_, session) -> session, run; init=run.initial)

origin(source) = source
origin(restoration::Restoration) = restoration.source
predecessor(::Session) = (; predecessor=nothing, predecessor_failed=false)
predecessor(handle::RunHandle) = (; predecessor=handle.id, predecessor_failed=istaskfailed(handle.task))

initialsession(session::Session) = session
function initialsession(handle::RunHandle)
    wait(handle.task; throw=false)
    handle.checkpoint[]
end

initialsession(session::Session, agent, ::Nothing) = session, costaccount(agent.journal)
initialsession(source, agent, account) = initialsession(source), account[]
initialsession(handle::RunHandle, agent, ::Nothing) = initialsession(handle), handle.account[]
function initialsession(restoration::Restoration, agent, account)
    session = initialsession(restoration.source)
    record = journalcheckpoint(restoration.journal, session.id)
    restore(checkpoint(record)), costaccount(restoration.journal, record, agent.settings.prices)
end

function execute!(handle::RunHandle, agent, source, funding, observe, driver)
    (; id, session, clock) = handle
    previous = origin(source)
    logger = logging(agent)
    handle.queued && rundiagnostic(logger, session, id, :run_waiting, (; predecessor=previous.id))
    initial, account = initialsession(source, agent, funding)
    handle.checkpoint[] = initial
    handle.account[] = account
    clock.started[] = time_ns()
    rundiagnostic(logger, session, id, :run_active, (; queued_ms=elapsedms(clock.scheduled), predecessor(previous)...))
    run = Run(agent, initial, account, handle, observe, skills(agent))
    publish!(run, initial, :account, account)
    current = handle.checkpoint[] = driver(run)
    outcome = isactive(handle) ? runend(step(current.history)) : :stopped
    tracepoint(run, current, :run_ended, (; outcome, duration_ms=elapsedms(clock.scheduled)))
    publish!(run, current, :finished, current)
    current
end

function complete!(handle, onresult, event)
    result = runresult(handle, event)
    onresult(result)
    put!(handle.result, result)
end

function drive!(handle, agent, source, account, observe, onresult, driver)
    session = try
        execute!(handle, agent, source, account, observe, driver)
    catch error
        backtrace = catch_backtrace()
        exception = failurefields(error, backtrace)
        rundiagnostic(logging(agent), handle.session, handle.id, :run_failed, (; duration_ms=elapsedms(handle.clock.scheduled), exception...))
        report!(RUN_INCIDENTS[], :runner, :run, error, backtrace)
        failure = modelfailure(error)
        complete!(handle, onresult, failure)
        emit!(handle, observe, Notice(handle.session, handle.id, :failed, failure.message))
        rethrow()
    finally
        handle.clock.finished[] = time_ns()
    end
    complete!(handle, onresult, step(session.history))
    session
end

function submit(agent::Agent, source, input::Union{Event,Nothing}=nothing; id::Symbol=gensym(:run), control=(), observe=identity, account=nothing, onresult=identity, register=identity, driver=drive)
    ready = Channel{RunHandle}(1)
    task = Threads.@spawn invokelatest(drive!, take!(ready), agent, source, account, observe, onresult, driver)
    previous = origin(source)
    handle = RunHandle(task, previous, id, input, control)
    bind(handle.events, task)
    bind(handle.result, task)
    register(handle)
    handoff!(previous)
    notice = Notice(handle.session, id, :started, handle)
    invokelatest(lognotice, logging(agent), notice)
    emit!(handle, observe, notice)
    put!(ready, handle)
end
