dependencies(::Type{Agent}) = (:policy, :context, :provider, :authentication, :journal, :limits)

struct ToolRequest{A,F,R}
    session::Session
    operation::Symbol
    arguments::A
    call_id::Symbol
    reply::F
    run::R
end

const PromptRevision = ActionResult{UserMessage{String}}
isaction(::PromptRevision) = true
nextactions(::FinalResponse, ::PromptRevision) = (Infer(),)

struct PendingReply
    id::Symbol
end

struct RunWake end

struct ActionInbox
    events::Channel{Union{ActionResult,PendingReply,RunWake}}
    pending::Set{Symbol}
    results::Vector{ActionResult}
    waits::Lockable{Set{Base.Event},ReentrantLock}
end

ActionInbox() = ActionInbox(Channel{Union{ActionResult,PendingReply,RunWake}}(Inf), Set{Symbol}(), ActionResult[], Lockable(Set{Base.Event}()))
Base.isempty(inbox::ActionInbox) = !isready(inbox.events)
Base.put!(inbox::ActionInbox, event) = put!(inbox.events, event)
receive!(inbox::ActionInbox, event::ActionResult) = push!(inbox.results, event)
receive!(inbox::ActionInbox, event::PendingReply) = push!(inbox.pending, event.id)
receive!(inbox::ActionInbox, ::RunWake) = nothing

function receive!(inbox::ActionInbox, edit::PromptRevision)
    filter!(event -> !(event isa PromptRevision), inbox.results)
    push!(inbox.results, edit)
end

function Base.take!(inbox::ActionInbox)
    empty!(inbox.results)
    while isready(inbox.events)
        receive!(inbox, take!(inbox.events))
    end
    Tuple(inbox.results)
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
    events::Union{Nothing,Channel{Notice}}
    result::Channel{RunResult}
end

lineage(session::Session) = session, false, Lockable(Dict{Symbol,RunHandle}()), ActionInbox()
lineage(handle::RunHandle) = handle.initial, !isready(handle), handle.children, handle.inbox

function RunHandle(task, origin, id, input, control, events=nothing)
    initial, queued, children, inbox = lineage(origin)
    signals = push!(collect(Threads.Atomic{Bool}, control), Threads.Atomic{Bool}(true))
    RunHandle(id, initial.id, initial, input, queued, task, RunClock(), signals, children, Ref(initial),
        Ref{CostAccount{USD}}(), inbox, Threads.Atomic{Bool}(false), events, Channel{RunResult}(1))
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

Base.isready(handle::RunHandle) = isready(handle.result)
function Base.fetch(handle::RunHandle)
    wait(handle.result)
    fetch(handle.task)
end
Base.wait(handle::RunHandle) = (fetch(handle); nothing)
Base.put!(handle::RunHandle, result::ActionResult) = put!(handle.inbox, result)
Base.put!(run::Run, result::ActionResult) = put!(run.handle, result)
function stop!(handle::RunHandle)
    last(handle.control)[] = false
    put!(handle.inbox, RunWake())
    lock(waits -> foreach(notify, waits), handle.inbox.waits)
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
plan(event::Union{FinalResponse,ToolsCompleted}, policy, session, handle) = handle.handoff[] ? () : finish(actions(policy, session, event), policy, handle.inbox)
actions(policy, session, event) = policy(session)
actions(::Policy, session, event) = nextactions(event, session.history)
finish(actions, policy, inbox) = actions
finish(::Tuple{}, ::Policy, inbox) = isempty(inbox.pending) ? () : AwaitReply()

Base.IteratorSize(::Type{<:Run}) = Base.SizeUnknown()
Base.eltype(::Type{<:Run}) = Session
Base.isdone(::Run) = false
Base.isdone(run::Run, session::Session) = isempty(run.handle.inbox) && plan(run, session) === ()
Base.iterate(run::Run) = beginrun!(run, run.handle.input)
# Keep tool requests adjacent to their results before delivering user edits.
Base.iterate(run::Run, session::Session) = receive!(run, session, step(session.history))
receive!(run::Run, session, ::ToolRequests) = receive!(run, session, ())
receive!(run::Run, session, ::Union{Event,Nothing}) = receive!(run, session, take!(run.handle.inbox))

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

emit!(handle::RunHandle, observe, notice) = observe(notice)
emit!(handle::RunHandle, ::Nothing, notice) = put!(handle.events, notice)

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

tracepoint(run, kind, fields=(;)) = rundiagnostic(logging(run.agent), run.handle.session, run.handle.id, kind, fields)

execute(run, session, ::Infer) = inference(computer(run.agent), run, session)

function inferlocal(run, session, tools=toolcatalog(run.agent.capabilities))
    settings, plugins = run.agent.settings, run.agent.plugins
    model = settings.model
    fields = (; model=model.model, protocol=model.protocol, thinking=model.thinking)
    started = time_ns()
    tracepoint(run, :provider_started, fields)
    headers = plugins.authentication(settings.authentication)
    conversation_id = last(run.account.path)
    directory = workdir(get(plugins, :shell, nothing))
    input = InferenceRequest(session.history, model, settings.system, tools, run.skills, headers, settings.options, resultbudget(settings), conversation_id, directory, settings.responses, hosted(run.agent))
    request = run.agent.context(input)
    received = false
    requested_at = time()
    assets = assetsource(get(plugins, :assets, nothing))
    response = ScopedValues.with(ASSET_SOURCE => assets) do
        plugins.provider(request, delta -> begin
            if !received
                received = true
                tracepoint(run, :provider_first_delta, (; duration_ms=elapsedms(started), kind=delta.kind))
            end
            publish!(run, session, :delta, delta)
        end)
    end
    tracepoint(run, :provider_finished, (; duration_ms=elapsedms(started), result_type=string(nameof(typeof(response)))))
    settings.prices === nothing ? priced(response, model, get(settings, :pricing, nothing), requested_at) : response
end

@nospecializeinfer function execute(run, session, @nospecialize(action::ExecuteTools))
    calls, tools = action.calls, run.agent.capabilities
    tasks = Vector{Task}(undef, length(calls))
    pending = Task[]
    for index in eachindex(tasks)
        call = calls[index]
        parallel = haskey(tools, call.name) && execution(tools[call.name]) isa ParallelTools
        parallel || drain!(pending)
        tasks[index] = submit(run.agent.scheduler, Job(executetool, run, session, call))
        push!(pending, tasks[index])
        parallel || drain!(pending)
    end
    drain!(pending)
    ToolsCompleted(ntuple(i -> toolresult(run, calls[i], tasks[i]), length(tasks)))
end

# Tool ordering depends on completion, not success.
function drain!(pending::Vector{Task})
    foreach(task -> wait(task; throw=false), pending)
    empty!(pending)
end

diagnostic(exception) = sprint(showerror, exception; context=:limit => true)

function toolresult(run, call, task)
    if istaskfailed(task)
        (; exception, backtrace) = last(current_exceptions(task))
        failure = ToolFailure(diagnostic(exception), string.(stacktrace(backtrace)))
        result = ToolResult(run, call, failure)
        tracepoint(run, :tool_failed, (; call_id=call.id, tool=call.name, ref=string(result.value.object)))
        result
    else
        fetch(task)
    end
end

ToolResult(run::Run, call, value) = ToolResult(call.id, Output(run.agent.objects, value, resultbudget(run.agent.settings)))

function executetool(run, session, call)
    fields = (; call_id=call.id, tool=call.name)
    started = time_ns()
    tracepoint(run, :tool_started, fields)
    invocation = parse(run.agent.capabilities[call.name], call.arguments)
    logger, sessionid, runid = logging(run.agent), session.id, run.handle.id
    trace = (kind, extra) -> rundiagnostic(logger, sessionid, runid, kind, (; fields..., extra...))
    value = ScopedValues.with(TOOL_TRACE => trace) do
        decision = authorize(CONVERSATION[], run, call)
        decision === nothing ? perform(run, session, invocation, call.id) : decision
    end
    status, outcome = toolstatus(value, call)
    tracepoint(run, status, (; fields..., duration_ms=elapsedms(started), outcome...))
    ToolResult(run, call, value)
end

toolstatus(value, call) = (:tool_finished, (;))
toolstatus(value::Output, call) = toolstatus(value.preview, call)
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
    submit(run.agent, intent.session, intent.input; id=intent.id, control=handle.control, observe=something(run.observe, identity), account=Ref(branch(run.account)), onresult=reply,
        register=child -> register!(handle.children, reply, child), driver=childdriver(computer(run.agent), run.agent))
    (; run=string(intent.id), session=string(intent.session.id))
end

function realize(run, intent::ResultIntent, reply)
    child = lock(children -> children[intent.id], run.handle.children)
    fetch(child.result)
end

runresult(handle, event::FinalResponse) = RunResult(handle.id, handle.session, isactive(handle) ? :complete : :stopped, event.content, nothing)
runresult(handle, event::Failure) = RunResult(handle.id, handle.session, :failed, nothing, eventtext(event))
runresult(handle, ::Union{Event,Nothing}) = RunResult(handle.id, handle.session, :stopped, nothing, nothing)

realize(run, ::StatusIntent, reply) = lock(children -> Tuple((; run=string(id), done=isready(handle)) for (id, handle) in children), run.handle.children)

drive(run::Run) = foldl((_, session) -> session, run; init=run.initial)

origin(source) = source
origin(restoration::Restoration) = restoration.source
predecessor(::Session) = (; predecessor=nothing)
predecessor(handle::RunHandle) = (; predecessor=handle.id)

initialsession(session::Session) = session
function initialsession(handle::RunHandle)
    wait(handle.result)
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
    handle.checkpoint[] = driver(run)
end

function complete!(handle, agent, observe, onresult)
    (; task, clock, session, id) = handle
    wait(task; throw=false)
    clock.finished[] = time_ns()
    event = istaskfailed(task) ? RunFailure(diagnostic(last(current_exceptions(task)).exception)) : step(fetch(task).history)
    result = runresult(handle, event)
    notice = result.status === :failed ? Notice(session, id, :failed, result.error) : Notice(session, id, :finished, handle.checkpoint[])
    logger = logging(agent)
    rundiagnostic(logger, session, id, :run_ended, (; outcome=result.status, duration_ms=elapsedms(clock.scheduled)))
    lognotice(logger, notice)
    emit!(handle, observe, notice)
    onresult(result)
    put!(handle.result, result)
end

function submit(agent::Agent, source, input::Union{Event,Nothing}=nothing; id::Symbol=gensym(:run), control=(), observe=nothing, account=nothing, onresult=identity, register=identity, driver=drive)
    ready = Channel{RunHandle}(1)
    task = Threads.@spawn invokelatest(execute!, take!(ready), agent, source, account, observe, driver)
    previous = origin(source)
    events = isnothing(observe) ? Channel{Notice}(Inf) : nothing
    handle = RunHandle(task, previous, id, input, control, events)
    # Bind the streams to delivery, leaving the worker's native exception intact for fetch.
    delivery = Threads.@spawn invokelatest(complete!, handle, agent, observe, onresult)
    isnothing(events) || bind(events, delivery)
    bind(handle.result, delivery)
    register(handle)
    handoff!(previous)
    notice = Notice(handle.session, id, :started, handle)
    invokelatest(lognotice, logging(agent), notice)
    emit!(handle, observe, notice)
    put!(ready, handle)
end
