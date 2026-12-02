struct Host
    state::Base.Lockable{Base.RefValue{NamedTuple},ReentrantLock}
    events::Channel{Notice}
    registry::PluginRegistry
end

function Host(agent::AgentSpec=AgentSpec(); session=Session(:main), registry=PluginRegistry(agent.plugins))
    state = (; agent, active=session.id, sessions=(; session.id => session), runs=(;), pending=(;))
    Host(Base.Lockable(Ref{NamedTuple}(state)), Channel{Notice}(Inf), registry)
end

function currenthost!(host, value)
    agent = value[].agent
    plugins = pluginprofile(host.registry).plugins
    plugins === agent.plugins || (value[] = merge(value[], (; agent=AgentSpec(plugins, agent.settings))))
    value[]
end

hoststate(host::Host) = lock(value -> currenthost!(host, value), host.state)
activesession(host::Host) = lock(value -> getproperty(value[].sessions, value[].active), host.state)

function updatehost(host::Host, change)
    lock(host.state) do value
        value[] = change(value[])
    end
end

function install!(host::Host, agent::AgentSpec)
    updatehost(host, state -> begin
        before = pluginprofile(host.registry).plugins
        updateplugins!(host.registry, agent.plugins; remove=setdiff(keys(before), keys(agent.plugins)))
        merge(state, (; agent))
    end)
    agent
end

remember(host::Host, notice::Notice) = remember(host, Val(notice.kind), notice.value)
remember(host::Host, ::Val, value) = value
remember(host::Host, ::Val{:commit}, commit::Commit) = remembersession(host, restore(commit))
remember(host::Host, ::Val{:finished}, session::Session) = remembersession(host, session)
remembersession(host::Host, session::Session) = updatehost(host, state -> merge(state, (; sessions=merge(state.sessions, NamedTuple{(session.id,)}((session,))))))

function remember(host::Host, ::Val{:started}, handle::RunHandle)
    updatehost(host, state -> begin
        pending = filter(handle -> !istaskdone(handle.task), get(state.pending, handle.session, ()))
        session = get(state.sessions, handle.session, handle.initial)
        merge(state, (; sessions=merge(state.sessions, NamedTuple{(handle.session,)}((session,))), runs=merge(state.runs, NamedTuple{(handle.session,)}((handle,))), pending=merge(state.pending, NamedTuple{(handle.session,)}(((pending..., handle),)))))
    end)
end

function observehost(host::Host, notice::Notice)
    remember(host, notice)
    publishhost(host, notice)
end

function submit(host::Host, text::AbstractString)
    parsed = Base.invokelatest(hoststate(host).agent.plugins.commands, text)
    Base.invokelatest(dispatchcommand, host, Val(parsed.name), parsed.argument)
end

function submit(host::Host, event::Event)
    lock(host.state) do value
        state = currenthost!(host, value)
        source = get(state.runs, state.active, getproperty(state.sessions, state.active))
        spawnrun(state.agent, source, event; observe=notice -> observehost(host, notice))
    end
end

dispatchcommand(host::Host, ::Val{:submit}, text) = submit(host, UserMessage(text))
dispatchcommand(host::Host, ::Val{:compact}, summary) = submit(host, ContextChanged(summary))

function dispatchcommand(host::Host, ::Val{:switch}, name)
    updatehost(host, state -> merge(state, (; active=Symbol(name))))
    activesession(host)
end

function dispatchcommand(host::Host, ::Val{:new}, name)
    session = Session(Symbol(name))
    remembersession(host, session)
    updatehost(host, state -> merge(state, (; active=session.id)))
    session
end

function dispatchcommand(host::Host, ::Val{:fork}, argument)
    arguments = split(argument)
    parent = activesession(host)
    through = parse(Int, get(arguments, 2, string(length(parent.history))))
    child = fork(parent, Symbol(first(arguments)); select=history -> Tuple(Iterators.take(history, through)))
    remembersession(host, child)
    updatehost(host, state -> merge(state, (; active=child.id)))
    child
end

function dispatchcommand(host::Host, ::Val{:resume}, name)
    lock(host.state) do value
        state = currenthost!(host, value)
        id = Symbol(name)
        source = get(state.runs, id, get(state.sessions, id, Session(id)))
        value[] = merge(state, (; active=id))
        agent = AgentSpec(merge(state.agent.plugins, (; policy=Returns(()))), state.agent.settings)
        spawnrun(agent, Restoration(source, state.agent.plugins.journal); observe=notice -> observehost(host, notice))
    end
end

function dispatchcommand(host::Host, ::Val{:model}, name)
    updatehost(host, state -> merge(state, (; agent=AgentSpec(state.agent.plugins, merge(state.agent.settings, (; model=Model(; state.agent.settings.model.protocol, state.agent.settings.model.endpoint, model=name, state.agent.settings.model.options)))))))
    "Model: $name"
end

function dispatchcommand(host::Host, ::Val{:skills}, names)
    selected = Tuple(split(names))
    updatehost(host, state -> merge(state, (; agent=AgentSpec(state.agent.plugins, merge(state.agent.settings, (; skills=merge(state.agent.settings.skills, (; selected))))))))
    join(selected, ", ")
end

dispatchcommand(host::Host, ::Val{:agents}, _) = join(("$(id): $(istaskdone(handle.task))" for (id, handle) in pairs(hoststate(host).runs)), "\n")
dispatchcommand(host::Host, ::Val{:settings}, _) = sprint(show, hoststate(host).agent.settings.model)
dispatchcommand(host::Host, ::Val{:help}, _) = "/new NAME · /switch NAME · /fork NAME [THROUGH] · /resume NAME · /model ID · /skills NAMES · /agents · /cancel · /compact SUMMARY · /settings · /quit"
dispatchcommand(host::Host, ::Val{:quit}, _) = Val(:quit)

function dispatchcommand(host::Host, ::Val{:cancel}, _)
    state = hoststate(host)
    foreach(stop!, get(state.pending, state.active, ()))
    "Stopping at the next action boundary."
end
