struct AgentSpec{P,S}
    plugins::P
    settings::S
end

struct Run{A,I,E,O,C,K,J}
    agent::A
    initial::Session
    input::I
    id::Symbol
    emit::E
    observe::O
    control::C
    skills::K
    children::J
end

struct RunHandle{C,J}
    session::Symbol
    id::Symbol
    initial::Session
    task::Task
    events::Channel{Notice}
    control::C
    children::J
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
    filter(Returns(allowed), run.agent.plugins.policy(session))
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
    run.agent.plugins.journal(:append, commit)
    publish(run, next, :commit, commit)
    publish(run, next, :usage, run.agent.plugins.usage((; history=next.history, prices=run.agent.settings.prices)))
    (next, next)
end

function execute(run::Run, session::Session, ::Infer)
    settings, plugins = run.agent.settings, run.agent.plugins
    headers = plugins.authentication(settings.authentication)
    request = plugins.context((; history=session.history, model=settings.model, system=settings.system, tools=toolcatalog(settings.tools), skills=run.skills, headers, options=settings.options))
    plugins.provider(request, delta -> publish(run, session, :delta, delta))
end

function execute(run::Run, session::Session, action::ExecuteTools)
    tasks = map(action.calls) do call
        Threads.@spawn ToolResult(call.id, perform(run, session, run.agent.plugins.tools((; catalog=run.agent.settings.tools, call))))
    end
    ToolsCompleted(fetch.(tasks))
end

function perform(run::Run, session::Session, invocation::Invocation{Role}) where Role
    request = (; session, invocation.operation, invocation.arguments)
    realize(run, getproperty(run.agent.plugins, Role)(request))
end

realize(::Run, value) = value

function realize(run::Run, intent::SpawnIntent)
    child = spawnrun(run.agent, intent.session, intent.input; id=intent.id, control=run.control, observe=run.observe)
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

function drive(agent, source, input, id, emit, observe, control, children, started)
    agent.plugins.logging(started)
    session = initialsession(source)
    run = Run(agent, session, input, id, emit, observe, control, agent.plugins.skills(agent.settings.skills), children)
    current = session
    for next in run
        current = next
    end
    publish(run, current, :finished, current)
    current
end

initialsession(session::Session) = session
initialsession(handle::RunHandle) = fetch(handle)
function initialsession(restoration::Restoration)
    session = initialsession(restoration.source)
    restore(restoration.journal(:load, session.id))
end

initialsnapshot(session::Session) = session
initialsnapshot(handle::RunHandle) = handle.initial
initialsnapshot(restoration::Restoration) = initialsnapshot(restoration.source)
childruns(::Session) = Base.Lockable(Dict{Symbol,RunHandle}())
childruns(handle::RunHandle) = handle.children
childruns(restoration::Restoration) = childruns(restoration.source)

function spawnrun(agent::AgentSpec, source, input::Union{Event,Nothing}=nothing; id::Symbol=gensym(:run), control=(), observe=Returns(nothing))
    events = Channel{Notice}(Inf)
    signals = (control..., Threads.Atomic{Bool}(true))
    children = childruns(source)
    emit = notice -> (observe(notice); put!(events, notice))
    ready = Base.Event()
    task = Threads.@spawn begin
        wait(ready)
        Base.invokelatest(drive, agent, source, input, id, emit, observe, signals, children, notice)
    end
    bind(events, task)
    initial = initialsnapshot(source)
    handle = RunHandle(initial.id, id, initial, task, events, signals, children)
    notice = Notice(handle.session, id, :started, handle)
    emit(notice)
    notify(ready)
    handle
end

swarm(agent, requests::NamedTuple) = map(request -> spawnrun(agent, request.session, request.input; id=request.id), requests)
