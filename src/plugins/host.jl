# Copy on update so readers keep a coherent snapshot without specializing on
# every combination of session names while holding the host lock.
struct SessionTable{T}
    entries::Dict{Symbol,T}
end

Base.getproperty(table::SessionTable, id::Symbol) = table[id]
Base.propertynames(table::SessionTable, ::Bool=false) = Tuple(keys(table))
Base.getindex(table::SessionTable, id::Symbol) = getfield(table, :entries)[id]
Base.get(table::SessionTable, id::Symbol, default) = get(getfield(table, :entries), id, default)
Base.haskey(table::SessionTable, id::Symbol) = haskey(getfield(table, :entries), id)
Base.keys(table::SessionTable) = keys(getfield(table, :entries))
Base.values(table::SessionTable) = values(getfield(table, :entries))
Base.pairs(table::SessionTable) = pairs(getfield(table, :entries))

function withentry(table::SessionTable, id, value)
    entries = copy(getfield(table, :entries))
    entries[id] = value
    SessionTable(entries)
end

struct Host{F}
    state::Base.Lockable{Base.RefValue{NamedTuple},ReentrantLock}
    events::Channel{Notice}
    registry::PluginRegistry
    savepreferences::F
end

function Host(agent::AgentSpec=AgentSpec(); session=Session(:main), registry=PluginRegistry(agent.plugins), savepreferences=Returns(nothing))
    sessions = SessionTable(Dict{Symbol,Session}(session.id => session))
    runs = SessionTable(Dict{Symbol,RunHandle}())
    pending = SessionTable(Dict{Symbol,Tuple}())
    owners = SessionTable(Dict{Symbol,Symbol}())
    state = (; agent, active=session.id, sessions, runs, pending, owners)
    Host(Base.Lockable(Ref{NamedTuple}(state)), Channel{Notice}(Inf), registry, savepreferences)
end

function currenthost!(host, value)
    agent = value[].agent
    plugins = pluginprofile(host.registry).plugins
    plugins === agent.plugins || (value[] = merge(value[], (; agent=AgentSpec(plugins, agent.settings))))
    value[]
end

hoststate(host::Host) = lock(value -> currenthost!(host, value), host.state)
activesession(host::Host) = lock(value -> visible(value[].sessions[value[].active]), host.state)

function updatehost(host::Host, change)
    lock(host.state) do value
        value[] = change(value[])
    end
end

function install!(host::Host, agent::AgentSpec)
    updatehost(host, state -> begin
        profile = reconcileplugins!(Returns(agent.plugins), host.registry)
        merge(state, (; agent=AgentSpec(profile.plugins, agent.settings)))
    end)
    agent
end

remember(host::Host, notice::Notice) = remember(host, Val(notice.kind), notice.value)
remember(host::Host, ::Val, value) = value
remember(host::Host, ::Val{:commit}, commit::Commit) = remembersession(host, restore(commit))
remember(host::Host, ::Val{:finished}, session::Session) = remembersession(host, session)
remembersession(host::Host, session::Session) = updatehost(host, state -> merge(state, (; sessions=withentry(state.sessions, session.id, session))))

function remember(host::Host, ::Val{:started}, handle::RunHandle)
    updatehost(host, state -> begin
        pending = filter(handle -> !istaskdone(handle.task), get(state.pending, handle.session, ()))
        session = get(state.sessions, handle.session, handle.initial)
        merge(state, (; sessions=withentry(state.sessions, handle.session, session),
                       runs=withentry(state.runs, handle.session, handle),
                       pending=withentry(state.pending, handle.session, (pending..., handle))))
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

function submit(host::Host, event::Event; adapt=identity)
    lock(host.state) do value
        state = currenthost!(host, value)
        enqueue!(host, state, adapt(state.agent), event)
    end
end

function enqueue!(host, state, agent, event)
    source = get(state.runs, state.active, getproperty(state.sessions, state.active))
    spawnrun(agent, source, event; observe=notice -> observehost(host, notice))
end

dispatchcommand(host::Host, ::Val{:submit}, text) = submit(host, UserMessage(text))
function dispatchcommand(host::Host, ::Val{:compact}, summary)
    lock(host.state) do value
        state = currenthost!(host, value)
        get(state.agent.plugins, :compaction, nothing) === nothing ? "Compaction is disabled." : enqueue!(host, state, state.agent, Compact(summary))
    end
end

function dispatchcommand(host::Host, ::Val{:fastmodel}, argument)
    name = strip(argument)
    (isempty(name) || any(isspace, name)) && return "Usage: /fastmodel ID|off"
    model = name == "off" ? "" : String(name)
    setpreferences!(host, (fast=(; model),), isempty(model) ? "Fast model disabled." : "Fast model: $model")
end

function dispatchcommand(host::Host, ::Val{:fastthinking}, argument)
    thinking = lowercase(strip(argument))
    thinking ∈ THINKING_LEVELS || return "Usage: /fastthinking $(join(THINKING_LEVELS, "|"))"
    supportsreasoning(hoststate(host).agent.settings.model) || return "This provider does not support /fastthinking."
    setpreferences!(host, (fast=(; thinking),), "Fast thinking: $thinking")
end

function dispatchcommand(host::Host, ::Val{:switch}, name)
    updatehost(host, state -> merge(state, (; active=Symbol(name))))
    activesession(host)
end

function addsession!(host, session::Session)
    lock(host.state) do value
        state = value[]
        if haskey(state.sessions, session.id)
            "Session $(session.id) already exists."
        else
            value[] = merge(state, (; active=session.id, sessions=withentry(state.sessions, session.id, session)))
            session
        end
    end
end

dispatchcommand(host::Host, ::Val{:new}, name) = addsession!(host, Session(Symbol(name)))

function dispatchcommand(host::Host, ::Val{:fork}, argument)
    arguments = split(argument)
    parent = activesession(host)
    through = parse(Int, get(arguments, 2, string(length(parent.history))))
    child = fork(parent, Symbol(first(arguments)); select=history -> Tuple(Iterators.take(history, through)))
    addsession!(host, child)
end

function dispatchcommand(host::Host, ::Val{:resume}, name)
    lock(host.state) do value
        state = currenthost!(host, value)
        id = Symbol(name)
        source = get(state.runs, id, get(state.sessions, id, Session(id)))
        value[] = merge(state, (; active=id))
        agent = AgentSpec(merge(state.agent.plugins, (; policy=Returns(()))), state.agent.settings)
        journal = state.agent.plugins.journal
        spawnrun(agent, Restoration(source, journal); observe=notice -> observechat(host, journal, notice, Val(notice.kind)))
    end
end

function setpreferences!(host, patch, message)
    lock(host.state) do value
        state = currenthost!(host, value)
        settings = state.agent.settings
        model = settings.model
        if haskey(get(patch, :model, (;)), :thinking) && !supportsreasoning(model)
            return "Use model.options to configure thinking for this protocol."
        end
        updated = settingsconfiguration(configuration(merge(settings, (; model=modelvalues(model))), patch))
        value[] = merge(state, (; agent=AgentSpec(state.agent.plugins, updated)))
        try
            host.savepreferences(model.protocol, patch)
            message
        catch error
            error isa InterruptException && rethrow()
            "$message (not saved: unable to write preferences)"
        end
    end
end

function dispatchcommand(host::Host, ::Val{:model}, argument)
    name = strip(argument)
    (isempty(name) || any(isspace, name)) && return "Usage: /model ID"
    setpreferences!(host, (model=(model=String(name),),), "Model: $name")
end

function dispatchcommand(host::Host, ::Val{:thinking}, argument)
    thinking = lowercase(strip(argument))
    if thinking == "next"
        model = hoststate(host).agent.settings.model
        previous = something(findfirst(==(model.thinking), THINKING_LEVELS), 0)
        thinking = THINKING_LEVELS[mod1(previous + 1, length(THINKING_LEVELS))]
    end
    thinking ∈ THINKING_LEVELS || return "Usage: /thinking $(join(THINKING_LEVELS, "|"))"
    setpreferences!(host, (model=(; thinking),), "Thinking: $thinking")
end

function dispatchcommand(host::Host, ::Val{:skills}, names)
    selected = Tuple(String.(split(names)))
    setpreferences!(host, (skills=(; selected),), isempty(selected) ? "No skills selected" : join(selected, ", "))
end

dispatchcommand(host::Host, ::Val{:agents}, _) = join(("$(id): $(istaskdone(handle.task))" for (id, handle) in pairs(hoststate(host).runs)), "\n")
dispatchcommand(host::Host, ::Val{:login}, _) = "Run `jf login` in your shell to sign in with ChatGPT."
dispatchcommand(host::Host, ::Val{:settings}, _) = settingsdescription(hoststate(host).agent.settings)
dispatchcommand(::Host, ::Val{:pair}, _) = "Open pairing in the interactive terminal."
dispatchcommand(host::Host, ::Val{:help}, _) = "/new NAME · /switch NAME · /fork NAME [THROUGH] · /resume NAME · /model ID · /thinking LEVEL · /fastmodel ID|off · /fastthinking LEVEL · /skills NAMES · /agents · /cancel · /compact [SUMMARY] · /login · /settings · /themes · /pair · /hotkeys · /reset-ui · /quit"
dispatchcommand(::Host, ::Val{Symbol("reset-ui")}, _) = "/reset-ui is only available in the interactive terminal."
function dispatchcommand(host::Host, ::Val{:hotkeys}, _)
    agent = hoststate(host).agent
    join(bindinghelp(Base.invokelatest(agent.plugins.keybindings, agent.settings.keys)), '\n')
end
dispatchcommand(host::Host, ::Val{:quit}, _) = Val(:quit)

function dispatchcommand(host::Host, ::Val{:cancel}, _)
    state = hoststate(host)
    ids = Iterators.flatten(((state.active,), messageids(state.sessions[state.active])))
    running = [handle for id in ids for handle in get(state.pending, id, ()) if !istaskdone(handle.task)]
    logging = state.agent.plugins.logging
    if isempty(running)
        previous = get(state.runs, state.active, nothing)
        rundiagnostic(logging, state.active, previous === nothing ? :none : previous.id, :cancel_ignored,
            (; last_run_failed=previous !== nothing && istaskfailed(previous.task)))
        return "No active run to stop."
    end
    for handle in running
        rundiagnostic(logging, handle.session, handle.id, :cancel_requested)
        stop!(handle)
    end
    "Stopping at the next action boundary."
end
