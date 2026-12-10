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

hostrequirements() = (:commands, :keybindings)

function currenthost(host, state)
    (; plugins, disabled) = registrystate(host.registry)
    agent = agentprofile(state.agent, plugins, disabled)
    agent === state.agent ? state : merge(state, (; agent))
end

hoststate(host::Host) = lock(value -> currenthost(host, value[]), host.state)
settings(host::Host) = lock(value -> value[].agent.settings, host.state)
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

target(state, selected) = something(selected, state.active)
parsecommand(agent::AgentSpec, text) = Base.invokelatest(agent.plugins.commands, text)

submit(host::Host, input; options...) = submit(host, nothing, input; options...)

function submit(host::Host, selected, text::AbstractString)
    state = hoststate(host)
    haskey(state.sessions, target(state, selected)) || return InvalidCommand("Choose an existing session.")
    parsed = parsecommand(state.agent, text)
    Base.invokelatest(dispatchcommand, host, selected, Val(parsed.name), parsed.argument)
end

function submit(host::Host, selected, event::Event; adapt=identity)
    lock(host.state) do value
        state = currenthost(host, value[])
        enqueue!(host, state, target(state, selected), adapt(state.agent), event)
    end
end

function enqueue!(host, state, id, agent, event)
    source = get(state.runs, id, state.sessions[id])
    spawnrun(agent, source, event; observe=Base.Fix1(observehost, host))
end

dispatchcommand(host::Host, selected, ::Val{:submit}, text, adapt=identity) = submit(host, selected, UserMessage(text); adapt)
function dispatchcommand(host::Host, selected, ::Val{:compact}, summary)
    lock(host.state) do value
        state = currenthost(host, value[])
        get(state.agent.plugins, :compaction, nothing) === nothing ? "Compaction is disabled." : enqueue!(host, state, target(state, selected), state.agent, Compact(summary))
    end
end

dispatchcommand(host::Host, selected, ::Val{:model}, argument) = selectmodel!(host, :model, argument)
dispatchcommand(host::Host, selected, ::Val{:fastmodel}, argument) = selectmodel!(host, :fast, argument)
dispatchcommand(host::Host, selected, ::Val{:thinking}, argument) = selecteffort!(host, :model, argument)
dispatchcommand(host::Host, selected, ::Val{:fastthinking}, argument) = selecteffort!(host, :fast, argument)

activate!(value, ::Nothing, id) = (value[] = merge(value[], (; active=id)))
activate!(value, ::Symbol, id) = nothing

function dispatchcommand(host::Host, selected, ::Val{:switch}, name)
    lock(host.state) do value
        session = get(value[].sessions, Symbol(name), nothing)
        session === nothing && return InvalidCommand("Choose an existing session.")
        activate!(value, selected, session.id)
        visible(session)
    end
end

function addsession!(value, selected, session::Session)
    state = value[]
    haskey(state.sessions, session.id) && return InvalidCommand("Session $(session.id) already exists.")
    value[] = merge(state, (; sessions=withentry(state.sessions, session.id, session)))
    activate!(value, selected, session.id)
    session
end

function dispatchcommand(host::Host, selected, ::Val{:new}, name)
    id = Symbol(isempty(strip(name)) ? "session-$(uuid4())" : name)
    lock(value -> addsession!(value, selected, Session(id)), host.state)
end

function dispatchcommand(host::Host, selected, ::Val{:fork}, argument)
    arguments = split(argument)
    length(arguments) in (1, 2) || return InvalidCommand("Enter a new session name and an optional history length.")
    lock(host.state) do value
        parent = visible(value[].sessions[target(value[], selected)])
        through = tryparse(Int, get(arguments, 2, string(length(parent.history))))
        through !== nothing && through >= 0 || return InvalidCommand("History length must be a non-negative integer.")
        child = fork(parent, Symbol(first(arguments)); select=history -> Tuple(Iterators.take(history, through)))
        addsession!(value, selected, child)
    end
end

function dispatchcommand(host::Host, selected, ::Val{:resume}, name)
    lock(host.state) do value
        state = currenthost(host, value[])
        id = Symbol(name)
        source = get(state.runs, id, get(state.sessions, id, Session(id)))
        activate!(value, selected, id)
        agent = AgentSpec(merge(state.agent.plugins, (; policy=Returns(()))), state.agent.settings)
        journal = state.agent.plugins.journal
        spawnrun(agent, Restoration(source, journal); observe=notice -> observechat(host, journal, notice, Val(notice.kind)))
    end
end

preferencevalue(settings, ::Val) = settings
preferencevalue(model::Model, ::Val{:model}) = modelvalues(model)
preferencevalue(settings, ::Union{Val{:web},Val{:cloudflare},Val{:read},Val{:intro}}) = (; (name => getproperty(settings, name) for name in propertynames(settings))...)

setpreferences!(host, patch, message) = setpreferences!(Returns((patch, message)), host)

function setpreferences!(change, host)
    lock(host.state) do value
        settings = value[].agent.settings
        result = change(settings)
        result isa AbstractString && return result
        patch, message = result
        current = (; (key => preferencevalue(get(settings, key, (;)), Val(key)) for key in keys(patch))...)
        updated = settingsconfiguration(configuration(merge(settings, current), patch))
        value[] = merge(value[], (; agent=AgentSpec(value[].agent.plugins, updated)))
        try
            host.savepreferences(settings.model.protocol, patch)
            message
        catch error
            error isa InterruptException && rethrow()
            "$message (not saved: unable to write preferences)"
        end
    end
end

function selectmodel!(host, slot, argument)
    name = String(strip(argument))
    fast = slot === :fast
    ismodelid(name) || return fast ? "Usage: /fastmodel ID|off" : "Usage: /model ID"
    id = fast && name == "off" ? "" : name
    agent = hoststate(host).agent
    current = modelslot(agent.settings, Val(slot))
    catalogue = isempty(id) || id == current.model || isempty(current.thinking) ? nothing : modelcatalogue(agent)
    selectmodel!(host, slot, id, catalogue)
end

function selectmodel!(host, slot, id, catalogue)
    entry = modelentry(catalogue, id)
    label = slot === :fast ? "Fast model" : "Model"
    setpreferences!(host) do settings
        current = modelslot(settings, Val(slot))
        keep = current.model == id || current.thinking in something(entry.efforts, ())
        thinking = keep ? current.thinking : ""
        (; slot => (; model=id, thinking)), "$label: $(isempty(id) ? "Off" : id)"
    end
end

function selecteffort!(host, slot, argument)
    agent = hoststate(host).agent
    supportsreasoning(agent.settings.model) || return "Use model.options to configure thinking for this protocol."
    current = modelslot(agent.settings, Val(slot))
    isempty(current.model) && return slot === :fast ? "Choose a Fast model first." : "Choose a model first."
    requested = strip(argument)
    catalogue = requested == "--default" ? nothing : modelcatalogue(agent)
    label = slot === :fast ? "Fast thinking" : "Thinking"
    setpreferences!(host) do settings
        model = modelslot(settings, Val(slot))
        isempty(model.model) && return "Choose a model first."
        entry = modelentry(catalogue, model.model)
        thinking = selecteffort(entry, requested, model.thinking)
        thinking === nothing ? efforthelp(entry) : ((; slot => (; thinking)), "$label: $(thinkingcaption(thinking))")
    end
end

function dispatchcommand(host::Host, selected, ::Val{:skills}, names)
    selected = Tuple(String.(split(names)))
    setpreferences!(host, (skills=(; selected),), isempty(selected) ? "No skills selected" : join(selected, ", "))
end

function agents(state)
    runs = collect(values(state.runs))
    for queued in values(state.pending)
        append!(runs, queued)
    end
    sort!(unique!(run -> run.task, runs); by=run -> run.clock.scheduled, rev=true)
end

function runstate(run::RunHandle)
    done = istaskdone(run.task)
    if istaskfailed(run.task) || (done && step(run.checkpoint[].history) isa Failure)
        :failed
    elseif !all(signal -> signal[], run.control)
        done ? :stopped : :stopping
    elseif done
        :complete
    elseif run.queued && iszero(run.clock.started[])
        :queued
    else
        :running
    end
end

function runseconds(run, now=time_ns())
    finished = run.clock.finished[]
    ((iszero(finished) ? now : finished) - run.clock.scheduled) ÷ 1_000_000_000
end

runcaption(state, seconds) = "$(uppercasefirst(string(state))) · $(seconds)s"

function dispatchcommand(host::Host, selected, ::Val{:agents}, _)
    runs = agents(hoststate(host))
    isempty(runs) ? "No agent runs." : join(("$(run.session): $(runcaption(runstate(run), runseconds(run)))" for run in runs), '\n')
end
dispatchcommand(::Host, selected, ::Val{:login}, _) = "Run `jf login` in your shell to sign in with ChatGPT."
dispatchcommand(host::Host, selected, ::Val{:settings}, _) = settingsdescription(hoststate(host).agent.settings)
dispatchcommand(::Host, selected, ::Union{Val{:web},Val{:pair}}, _) = "See the web links in the terminal."
dispatchcommand(::Host, selected, ::Val{:voice}, _) = "Use the live voice control in your interface."
dispatchcommand(::Host, selected, ::Val{:help}, _) = "/new NAME · /switch NAME · /fork NAME [THROUGH] · /resume NAME · /model ID · /thinking LEVEL · /fastmodel ID|off · /fastthinking LEVEL · /skills NAMES · /agents · /cancel · /compact [SUMMARY] · /login · /settings · /themes · /web · /hotkeys · /reset-ui · /quit"
dispatchcommand(::Host, selected, ::Val{Symbol("reset-ui")}, _) = "/reset-ui is only available in the interactive terminal."
function dispatchcommand(host::Host, selected, ::Val{:hotkeys}, _)
    agent = hoststate(host).agent
    join(bindinghelp(Base.invokelatest(agent.plugins.keybindings, agent.settings.keys)), '\n')
end
dispatchcommand(::Host, selected, ::Val{:quit}, _) = Val(:quit)

function dispatchcommand(host::Host, selected, ::Val{:cancel}, _)
    state = hoststate(host)
    session = target(state, selected)
    ids = Iterators.flatten(((session,), messageids(state.sessions[session])))
    running = [handle for id in ids for handle in get(state.pending, id, ()) if !istaskdone(handle.task)]
    logging = state.agent.plugins.logging
    if isempty(running)
        previous = get(state.runs, session, nothing)
        rundiagnostic(logging, session, previous === nothing ? :none : previous.id, :cancel_ignored,
            (; last_run_failed=previous !== nothing && istaskfailed(previous.task)))
        return "No active run to stop."
    end
    for handle in running
        rundiagnostic(logging, handle.session, handle.id, :cancel_requested)
        stop!(handle)
    end
    "Stopping at the next action boundary."
end
