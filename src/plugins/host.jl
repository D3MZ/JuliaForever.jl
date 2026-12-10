withentry(table::Base.PersistentDict, id, value) = Base.PersistentDict(table, id => value)

struct Host{F}
    state::Mailbox{Base.RefValue{NamedTuple}}
    events::Channel{Notice}
    registry::PluginRegistry
    savepreferences::F
end

function Host(agent::AgentSpec=AgentSpec(); session=Session(:main), registry=PluginRegistry(agent.plugins), savepreferences=Returns(nothing))
    sessions = Base.PersistentDict{Symbol,Session}(session.id => session)
    runs = Base.PersistentDict{Symbol,RunHandle}()
    pending = Base.PersistentDict{Symbol,Tuple}()
    owners = Base.PersistentDict{Symbol,Symbol}()
    state = (; agent, active=session.id, sessions, runs, pending, owners)
    Host(Mailbox(Ref{NamedTuple}(state)), Channel{Notice}(Inf), registry, savepreferences)
end

hostrequirements() = (:commands, :keybindings)

function currenthost(host, state)
    (; plugins, disabled) = registrystate(host.registry)
    agent = agentprofile(state.agent, plugins, disabled)
    agent === state.agent ? state : merge(state, (; agent))
end

hoststate(host::Host) = request(value -> currenthost(host, value[]), host.state)
activesession(host::Host) = request(value -> visible(value[].sessions[value[].active]), host.state)

updatehost(host::Host, change) = request(value -> value[] = change(value[]), host.state)

function install!(host::Host, agent::AgentSpec)
    updatehost(host, state -> begin
        profile = reconcileplugins!(Returns(agent.plugins), host.registry)
        merge(state, (; agent=AgentSpec(profile.plugins, agent.settings)))
    end)
    agent
end

remember(state, notice::Notice) = remember(state, Val(notice.kind), notice.value)
remember(state, ::Val, value) = state
remember(state, ::Val{:commit}, commit::Commit) = remember(state, Val(:finished), restore(commit))
remember(state, ::Val{:finished}, session::Session) = merge(state, (; sessions=withentry(state.sessions, session.id, session)))

function remember(state, ::Val{:started}, handle::RunHandle)
    pending = filter(handle -> !istaskdone(handle.task), get(state.pending, handle.session, ()))
    session = get(state.sessions, handle.session, handle.initial)
    merge(state, (; sessions=withentry(state.sessions, handle.session, session),
                   runs=withentry(state.runs, handle.session, handle),
                   pending=withentry(state.pending, handle.session, (pending..., handle))))
end

observehost(host::Host, notice::Notice) = request(value -> (value[] = remember(value[], notice); publishhost(host, notice)), host.state)

dispatchcommand(host::Host, arguments...) = request(value -> Base.invokelatest(hostcommand, value, host, arguments...), host.state)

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
    request(host.state) do value
        state = currenthost(host, value[])
        enqueue!(host, state, target(state, selected), adapt(state.agent), event)
    end
end

function enqueue!(host, state, id, agent, event)
    source = get(state.runs, id, state.sessions[id])
    spawnrun(agent, source, event; observe=Base.Fix1(observehost, host))
end

hostcommand(value, host::Host, selected, ::Val{:submit}, text, adapt=identity) = submit(host, selected, UserMessage(text); adapt)
function hostcommand(value, host::Host, selected, ::Val{:compact}, summary)
    state = currenthost(host, value[])
    get(state.agent.plugins, :compaction, nothing) === nothing ? "Compaction is disabled." : enqueue!(host, state, target(state, selected), state.agent, Compact(summary))
end

function hostcommand(value, host::Host, selected, ::Val{:fastmodel}, argument)
    name = strip(argument)
    (isempty(name) || any(isspace, name)) && return "Usage: /fastmodel ID|off"
    model = name == "off" ? "" : String(name)
    setpreferences!(host, (fast=(; model),), isempty(model) ? "Fast model disabled." : "Fast model: $model")
end

function hostcommand(value, host::Host, selected, ::Val{:fastthinking}, argument)
    thinking = lowercase(strip(argument))
    thinking ∈ THINKING_LEVELS || return "Usage: /fastthinking $(join(THINKING_LEVELS, "|"))"
    supportsreasoning(value[].agent.settings.model) || return "This provider does not support /fastthinking."
    setpreferences!(host, (fast=(; thinking),), "Fast thinking: $thinking")
end

activate!(value, ::Nothing, id) = (value[] = merge(value[], (; active=id)))
activate!(value, ::Symbol, id) = nothing

function hostcommand(value, host::Host, selected, ::Val{:switch}, name)
    session = get(value[].sessions, Symbol(name), nothing)
    session === nothing && return InvalidCommand("Choose an existing session.")
    activate!(value, selected, session.id)
    visible(session)
end

function addsession!(value, selected, session::Session)
    state = value[]
    haskey(state.sessions, session.id) && return InvalidCommand("Session $(session.id) already exists.")
    value[] = merge(state, (; sessions=withentry(state.sessions, session.id, session)))
    activate!(value, selected, session.id)
    session
end

function hostcommand(value, host::Host, selected, ::Val{:new}, name)
    id = Symbol(isempty(strip(name)) ? "session-$(uuid4())" : name)
    addsession!(value, selected, Session(id))
end

function hostcommand(value, host::Host, selected, ::Val{:fork}, argument)
    arguments = split(argument)
    length(arguments) in (1, 2) || return InvalidCommand("Enter a new session name and an optional history length.")
    parent = visible(value[].sessions[target(value[], selected)])
    through = tryparse(Int, get(arguments, 2, string(length(parent.history))))
    through !== nothing && through >= 0 || return InvalidCommand("History length must be a non-negative integer.")
    child = fork(parent, Symbol(first(arguments)); select=history -> Tuple(Iterators.take(history, through)))
    addsession!(value, selected, child)
end

function hostcommand(value, host::Host, selected, ::Val{:resume}, name)
    state = currenthost(host, value[])
    id = Symbol(name)
    source = get(state.runs, id, get(state.sessions, id, Session(id)))
    activate!(value, selected, id)
    agent = AgentSpec(merge(state.agent.plugins, (; policy=Returns(()))), state.agent.settings)
    journal = state.agent.plugins.journal
    spawnrun(agent, Restoration(source, journal); observe=notice -> observechat(host, journal, notice, Val(notice.kind)))
end

preferencevalue(settings, ::Val) = settings
preferencevalue(model::Model, ::Val{:model}) = modelvalues(model)
preferencevalue(settings, ::Union{Val{:web},Val{:cloudflare},Val{:read},Val{:intro}}) = (; (name => getproperty(settings, name) for name in propertynames(settings))...)

function setpreferences!(host, patch, message)
    request(host.state) do value
        state = value[]
        settings = state.agent.settings
        model = settings.model
        if haskey(get(patch, :model, (;)), :thinking) && !supportsreasoning(model)
            return "Use model.options to configure thinking for this protocol."
        end
        current = (; (key => preferencevalue(get(settings, key, (;)), Val(key)) for key in keys(patch))...)
        updated = settingsconfiguration(configuration(merge(settings, current), patch))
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

function hostcommand(value, host::Host, selected, ::Val{:model}, argument)
    name = strip(argument)
    (isempty(name) || any(isspace, name)) && return "Usage: /model ID"
    setpreferences!(host, (model=(model=String(name),),), "Model: $name")
end

function hostcommand(value, host::Host, selected, ::Val{:thinking}, argument)
    thinking = lowercase(strip(argument))
    if thinking == "next"
        model = value[].agent.settings.model
        previous = something(findfirst(==(model.thinking), THINKING_LEVELS), 0)
        thinking = THINKING_LEVELS[mod1(previous + 1, length(THINKING_LEVELS))]
    end
    thinking ∈ THINKING_LEVELS || return "Usage: /thinking $(join(THINKING_LEVELS, "|"))"
    setpreferences!(host, (model=(; thinking),), "Thinking: $thinking")
end

function hostcommand(value, host::Host, selected, ::Val{:skills}, names)
    selected = Tuple(String.(split(names)))
    setpreferences!(host, (skills=(; selected),), isempty(selected) ? "No skills selected" : join(selected, ", "))
end

function agents(state)
    runs = Iterators.flatten((values(state.runs), Iterators.flatten(values(state.pending))))
    sort!(unique!(run -> run.task, collect(runs)); by=run -> run.clock.scheduled, rev=true)
end

function runstate(run::RunHandle)
    done = istaskdone(run.task)
    if istaskfailed(run.task) || (done && step(run.checkpoint[].history) isa Failure)
        :failed
    elseif !all(isopen, run.control)
        done ? :stopped : :stopping
    elseif done
        :complete
    elseif run.queued && iszero(clocktime(run.clock.started))
        :queued
    else
        :running
    end
end

function runseconds(run, now=time_ns())
    finished = clocktime(run.clock.finished)
    ((iszero(finished) ? now : finished) - run.clock.scheduled) ÷ 1_000_000_000
end

runcaption(state, seconds) = "$(uppercasefirst(string(state))) · $(seconds)s"

function hostcommand(value, host::Host, selected, ::Val{:agents}, _)
    runs = agents(value[])
    isempty(runs) ? "No agent runs." : join(("$(run.session): $(runcaption(runstate(run), runseconds(run)))" for run in runs), '\n')
end
hostcommand(value, ::Host, selected, ::Val{:login}, _) = "Run `jf login` in your shell to sign in with ChatGPT."
hostcommand(value, host::Host, selected, ::Val{:settings}, _) = settingsdescription(currenthost(host, value[]).agent.settings)
hostcommand(value, ::Host, selected, ::Union{Val{:web},Val{:pair}}, _) = "See the web links in the terminal."
hostcommand(value, ::Host, selected, ::Val{:voice}, _) = "Use the live voice control in your interface."
hostcommand(value, ::Host, selected, ::Val{:help}, _) = "/new NAME · /switch NAME · /fork NAME [THROUGH] · /resume NAME · /model ID · /thinking LEVEL · /fastmodel ID|off · /fastthinking LEVEL · /skills NAMES · /agents · /cancel · /compact [SUMMARY] · /login · /settings · /themes · /web · /hotkeys · /reset-ui · /quit"
hostcommand(value, ::Host, selected, ::Val{Symbol("reset-ui")}, _) = "/reset-ui is only available in the interactive terminal."
function hostcommand(value, host::Host, selected, ::Val{:hotkeys}, _)
    agent = currenthost(host, value[]).agent
    join(bindinghelp(Base.invokelatest(agent.plugins.keybindings, agent.settings.keys)), '\n')
end
hostcommand(value, ::Host, selected, ::Val{:quit}, _) = Val(:quit)

function hostcommand(value, host::Host, selected, ::Val{:cancel}, _)
    state = currenthost(host, value[])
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
