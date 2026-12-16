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

function withentry(table, id, value)
    entries = copy(getfield(table, :entries))
    entries[id] = value
    SessionTable(entries)
end

mutable struct HostState
    @atomic value::NamedTuple
end
Base.getindex(state::HostState) = @atomic state.value
Base.setindex!(state::HostState, value) = @atomic state.value = value

struct Host{F,R,P}
    state::Lockable{HostState,ReentrantLock}
    events::Channel{Notice}
    registry::P
    savepreferences::F
    repair::R
end

Session(journal::Journal, id::Symbol) = lock(tail -> tail.session, journalguard(journal, id))
Session(journal::MemoryJournal, id::Symbol) = lock(records -> Session(id, get(records, id, nothing)), journal.records)
Session(id::Symbol, ::Nothing) = Session(id)
Session(id::Symbol, record::Union{Commit,CostCheckpoint}) = Session(id, restore(checkpoint(record)).history)

function Host(agent::Agent=Agent(); session=Session(agent.journal, :main), registry=get(PluginRegistry, agent.settings, :pluginregistry), savepreferences=(_, patch) -> patch, repair=nothing)
    entries = Dict{Symbol,Session}(id => restore(agent.journal(:load, id)) for id in messageids(session))
    entries[session.id] = session
    sessions = SessionTable(entries)
    runs = SessionTable(Dict{Symbol,RunHandle}())
    pending = SessionTable(Dict{Symbol,Tuple}())
    owners = SessionTable(Dict{Symbol,Symbol}(id => session.id for id in messageids(session)))
    desk = Desk(agent.journal, agent.settings)
    access = WebAccess(storage(agent.journal, "devices.json"), agent.settings.web)
    state = (; agent, active=session.id, sessions, runs, pending, owners, desk, access)
    host = Host(Lockable(HostState(state), registry.snapshot.lock), Channel{Notice}(Inf), registry, savepreferences, repair)
    restorechats!(host)
    install!(host, agent; source=registry)
    host
end

dependencies(::Type{<:Host}) = (dependencies(Agent)..., :commands, :keybindings, :settings)
componententries(host::Host) = componententries(settings(host))
hoststate(host) = host.state.value[]
settings(host::Host) = host.state.value[].agent.settings
activesession(host) = lock(value -> visible(value[].sessions[value[].active]), host.state)

function updatehost(host, change)
    lock(host.state) do value
        value[] = change(value[])
    end
end

function install!(host, agent; source=get(agent.settings, :pluginregistry, nothing))
    configure!(host.registry, unregistered(source, agent), agent.settings; host, agent, source)
    agent
end

snapshot!(host::Host, ::Nothing, plugins, tools) = snapshot!(host, hoststate(host).agent, plugins, tools)
function snapshot!(host::Host, agent::Agent, plugins, tools)
    settings = Base.structdiff(agent.settings, NamedTuple{(:pluginregistry,)})
    snapshot = Agent(plugins, merge(settings, (; tools)); scheduler=agent.scheduler)
    updatehost(host, state -> merge(state, (; agent=snapshot)))
    snapshot
end

function Base.close(host::Host)
    lock(host.state) do _
        registry = host.registry
        reconcileplugins!(registry, registry.snapshot.value, (), (; host=nothing, roles=(), tools=(;)))
        close(host.events)
    end
end

remember(host, notice::Notice) = remember(host, Val(notice.kind), notice.value)
remember(host, ::Val, value) = value
remember(host, ::Val{:commit}, commit::Commit) = remembersession(host, restore(commit))
remember(host, ::Val{:finished}, session::Session) = remembersession(host, session)
remembersession(host, session) = updatehost(host, state -> merge(state, (; sessions=withentry(state.sessions, session.id, session))))

function remember(host, ::Val{:started}, handle::RunHandle)
    updatehost(host, state -> begin
        pending = filter(handle -> !istaskdone(handle.task), get(state.pending, handle.session, ()))
        session = get(state.sessions, handle.session, handle.initial)
        merge(state, (; sessions=withentry(state.sessions, handle.session, session),
                       runs=withentry(state.runs, handle.session, handle),
                       pending=withentry(state.pending, handle.session, (pending..., handle))))
    end)
end

function activity!(host)
    updatehost(host, state -> haskey(state, :labels) ? state : merge(state, (; labels=Base.Semaphore(state.agent.settings.instructions.tool_label_concurrency))))
end

function observehost(host, notice)
    remember(host, notice)
    publishhost(host, notice)
    if notice.kind === :commit
        state = host.state.value[]
        if haskey(state, :labels) && fastenabled(state.agent.settings)
            queuelabels!(Fix1(publishhost, host), Fix1(describecall, state.agent), state.labels, notice)
        end
    end
    trigger!(host, notice)
    notice
end

target(state, selected) = something(selected, state.active)
parsecommand(agent::Agent, text) = invokelatest(agent.plugins.commands, text)

submit(host::Host, input; options...) = submit(host, nothing, input; options...)

function submit(host::Host, selected, text::AbstractString, context...)
    state = hoststate(host)
    if haskey(state.sessions, target(state, selected))
        parsed = parsecommand(state.agent, text)
        submit(host, selected, Val(parsed.name), parsed.argument, context...)
    else
        InvalidCommand("Choose an existing session.")
    end
end

submit(host::Host, selected, action::Val, argument, context...) = invokelatest(dispatchcommand, host, selected, action, argument, context...)
submit(host::Host, selected, event::Event; adapt=identity) = enqueue!(host, selected, event, adapt)

function enqueue!(host::Host, selected, event, adapt; client="")
    ScopedValues.with(RUN_INCIDENTS => repairsink(host)) do
        lock(host.state) do value
            state = value[]
            chat = target(state, selected)
            ScopedValues.with(CONVERSATION => Conversation(host, chat, client)) do
                enqueue!(host, state, chat, adapt(projectagent(host, state, chat)), event)
            end
        end
    end
end

function enqueue!(host, state, id, agent, event)
    source = get(state.runs, id, state.sessions[id])
    submit(agent, source, event; observe=Fix1(observehost, host))
end

dispatchcommand(host, selected, ::Val{:submit}, text, adapt=identity) = submit(host, selected, UserMessage(text); adapt)
dispatchcommand(host, selected, ::Val{:compact}, summary) = haskey(hoststate(host).agent.plugins, :compaction) ? submit(host, selected, Compact(summary)) : InvalidCommand("Compaction is disabled.")

activate!(value, ::Nothing, id) = (value[] = merge(value[], (; active=id)))
activate!(value, ::Symbol, id) = value[]

function dispatchcommand(host, selected, ::Val{:switch}, name)
    lock(host.state) do value
        switchsession!(value, selected, get(value[].sessions, Symbol(name), nothing))
    end
end

switchsession!(value, selected, ::Nothing) = InvalidCommand("Choose an existing session.")
function switchsession!(value, selected, session::Session)
    activate!(value, selected, session.id)
    visible(session)
end

function addsession!(value, selected, session, options=chatsettings(value[].desk, session.id))
    state = value[]
    if haskey(state.sessions, session.id)
        InvalidCommand("Session $(session.id) already exists.")
    else
        registerchat!(state.desk, session.id, options)
        value[] = merge(state, (; sessions=withentry(state.sessions, session.id, session)))
        activate!(value, selected, session.id)
        session
    end
end

function dispatchcommand(host, selected, ::Val{:new}, name)
    id = Symbol(isempty(strip(name)) ? "session-$(uuid4())" : name)
    lock(value -> addsession!(value, selected, Session(id)), host.state)
end

function dispatchcommand(host, selected, ::Val{:fork}, argument)
    arguments = split(argument)
    length(arguments) in (1, 2) ? forksession!(host, selected, arguments) : InvalidCommand("Usage: $(commandsyntax(:fork))")
end

function forksession!(host, selected, arguments)
    lock(host.state) do value
        parent = visible(value[].sessions[target(value[], selected)])
        through = tryparse(Int, get(arguments, 2, string(length(parent.history))))
        if through !== nothing && through >= 0
            child = fork(parent, Symbol(first(arguments)); select=history -> Tuple(Iterators.take(history, through)))
            addsession!(value, selected, child)
        else
            InvalidCommand("History length must be a nonnegative integer.")
        end
    end
end

function dispatchcommand(host, selected, ::Val{:resume}, name)
    lock(host.state) do value
        state = value[]
        id = Symbol(name)
        source = get(state.runs, id, get(state.sessions, id, Session(id)))
        activate!(value, selected, id)
        agent = Agent(merge(state.agent.plugins, (; policy=Returns(()))), state.agent.settings; scheduler=state.agent.scheduler)
        journal = state.agent.journal
        ScopedValues.with(RUN_INCIDENTS => repairsink(host)) do
            submit(agent, Restoration(source, journal); observe=notice -> observechat(host, journal, notice, Val(notice.kind)))
        end
    end
end

preferencevalue(settings, ::Val) = settings
preferencevalue(settings, ::Union{Val{:model},Val{:web},Val{:cloudflare},Val{:read},Val{:intro},Val{:model_catalogue}}) = settingsfields(settings)

setpreferences!(host, patch, message) = setpreferences!(Returns((patch, message)), host)

function setpreferences!(change, host)
    lock(host.state) do value
        state = value[]
        result = change(state.agent.settings)
        if result isa AbstractString
            result
        else
            patch, message = result
            settings = patchedsettings(state.agent.settings, patch)
            value[] = merge(state, (; agent=Agent(state.agent.plugins, settings; scheduler=state.agent.scheduler)))
            persistpreferences(host, state.agent.settings.model.protocol, patch, message)
        end
    end
end

function patchedsettings(settings, patch)
    current = (; (key => preferencevalue(get(settings, key, (;)), Val(key)) for key in keys(patch))...)
    resolvesettings(mergesettings(merge(settings, current), patch))
end

function persistpreferences(host, protocol, patch, message)
    try
        host.savepreferences(protocol, patch)
        message
    catch error
        error isa InterruptException && rethrow()
        "$message (preferences write failed)"
    end
end

dispatchcommand(host, selected, ::Val{:model}, argument) = selectmodel!(host, :model, argument)
dispatchcommand(host, selected, ::Val{:fastmodel}, argument) = selectmodel!(host, :fast, argument)
dispatchcommand(host, selected, ::Val{:thinking}, argument) = selecteffort!(host, :model, argument)
dispatchcommand(host, selected, ::Val{:fastthinking}, argument) = selecteffort!(host, :fast, argument)

modelmessage(slot, id) = isempty(id) ? "Fast model disabled." : "$(modellabel(slot)): $id"

function selectmodel!(host, slot, argument)
    name = String(strip(argument))
    fast = slot === :fast
    ismodelid(name) || return "Usage: $(commandsyntax(fast ? :fastmodel : :model))"
    id = fast && name == "off" ? "" : name
    agent = hoststate(host).agent
    current = modelslot(agent.settings, Val(slot))
    needsmetadata = !isempty(id) && id != current.model && !isempty(current.thinking)
    selectmodel!(host, slot, id, needsmetadata ? modelcatalogue(agent) : nothing)
end

function selectmodel!(host, slot, id, catalogue)
    entry = modelentry(catalogue, id)
    setpreferences!(host) do settings
        current = modelslot(settings, Val(slot))
        keep = current.model == id || current.thinking in something(entry.efforts, ())
        model = keep || isempty(current.thinking) ? (; model=id) : (; model=id, thinking="")
        (; slot => model), modelmessage(slot, id)
    end
end

function selecteffort!(host, slot, argument)
    agent = hoststate(host).agent
    supportsreasoning(agent.settings.model) || return "Set this provider's thinking in model.options."
    current = modelslot(agent.settings, Val(slot))
    isempty(current.model) && return "Choose a $(lowercase(modellabel(slot))) first."
    requested = strip(argument)
    catalogue = requested == "--default" ? nothing : modelcatalogue(agent)
    label = slot === :fast ? "Fast thinking" : "Thinking"
    setpreferences!(host) do settings
        model = modelslot(settings, Val(slot))
        isempty(model.model) && return "Choose a $(lowercase(modellabel(slot))) first."
        entry = modelentry(catalogue, model.model)
        thinking = selecteffort(entry, requested, model.thinking)
        thinking === nothing ? efforthelp(entry) : ((; slot => (; thinking)), "$label: $(thinkingcaption(thinking))")
    end
end

function dispatchcommand(host, selected, ::Val{:skills}, names)
    selected = Tuple(String.(split(names)))
    setpreferences!(host, (skills=(; selected),), isempty(selected) ? "No skills selected" : join(selected, ", "))
end

function agentlabel(state, run::RunHandle)
    chat = owner(state, run.session)
    input = chat === run.session ? run.input : first(run.initial.history)
    agentlabel(chat, input)
end

agentlabel(chat, input) = string(chat)
function agentlabel(chat, input::UserMessage)
    prompt = join(split(sanitize(eventtext(input))), ' ')
    isempty(prompt) ? string(chat) : "$chat · $prompt"
end

function agents(state)
    runs = collect(values(state.runs))
    for queued in values(state.pending)
        append!(runs, queued)
    end
    sort!(unique!(run -> run.task, runs); by=run -> run.clock.scheduled, rev=true)
end

function runstate(run)
    done = istaskdone(run.task)
    if istaskfailed(run.task) || (done && step(run.checkpoint[].history) isa Failure)
        :failed
    elseif !isactive(run)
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

function dispatchcommand(host, selected, ::Val{:agents}, _)
    runs = agents(hoststate(host))
    isempty(runs) ? "No agent runs." : join(("$(run.session): $(runcaption(runstate(run), runseconds(run)))" for run in runs), '\n')
end
dispatchcommand(host, selected, ::Val{:login}, _) = "ChatGPT sign-in: `jf login` in your shell."
dispatchcommand(host, selected, ::Val{:settings}, _) = settingsdescription(hoststate(host).agent.settings)
dispatchcommand(host, selected, ::Union{Val{:web},Val{:pair}}, _) = "Web links appear in the terminal."
dispatchcommand(host, selected, ::Val{:voice}, _) = "Use your interface's live voice control."
dispatchcommand(host, selected, ::Val{:help}, _) = commandhelp()
dispatchcommand(host, selected, ::Val{Symbol("reset-ui")}, _) = "/reset-ui requires the interactive terminal."
function dispatchcommand(host, selected, ::Val{:hotkeys}, _)
    agent = hoststate(host).agent
    join(bindinghelp(invokelatest(agent.plugins.keybindings, agent.settings.keys)), '\n')
end
dispatchcommand(host, selected, ::Val{:quit}, _) = Val(:quit)

function dispatchcommand(host, selected, ::Val{:cancel}, _)
    state = hoststate(host)
    session = target(state, selected)
    ids = slots(state.sessions[session])
    running = [handle for id in ids for handle in get(state.pending, id, ()) if !istaskdone(handle.task)]
    logger = logging(state.agent)
    if isempty(running)
        previous = get(state.runs, session, nothing)
        rundiagnostic(logger, session, previous === nothing ? :none : previous.id, :cancel_ignored,
            (; last_run_failed=previous !== nothing && istaskfailed(previous.task)))
        "No active run."
    else
        for handle in running
            rundiagnostic(logger, handle.session, handle.id, :cancel_requested)
            stop!(handle)
        end
        "Stopping at next action boundary."
    end
end
