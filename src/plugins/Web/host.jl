include("controls.jl")

struct ComponentController{M}
    host::Host
    metadata::M
end

function ComponentController(host::Host; metadata=(;))
    if !isempty(metadata)
        registry = host.registry
        lock(registry.snapshot) do state
            entries = copy(registry.loader.entries)
            aliases = merge(componententries(host), metadata)
            for name in Iterators.flatten(toolnames(info) for info in metadata)
                haskey(state[].tools, name) && (entries[toolid(name)] = toolentry(name, state[].tools[name], aliases))
            end
            reconcileplugins!(registry, state, values(entries), state[])
        end
    end
    ComponentController(host, metadata)
end

pluginmetadata(loader, source::PluginSource, entries, name) = declaration(loader, loader.cache, source).metadata
pluginmetadata(loader, config, entries, name) = haskey(entries, name) ? entries[name].metadata : pluginmetadata(name)

dependencies(::Type{ComponentController}) = (dependencies(Host)..., :web)

function componentcatalog(controller::ComponentController)
    registry = controller.host.registry
    lock(registry.snapshot) do state
        (; plugins, generation) = state[].profile
        definitions = componententries(controller.host)
        requiredroles = dependencies(ComponentController)
        entries = map(state[].roles) do name
            entry = registry.loader.entries[name]
            info = pluginmetadata(registry.loader, entry.config, definitions, name)
            metadata = merge(info, get(controller.metadata, name, (;)))
            required = name ∈ requiredroles
            waiting = !entry.disabled && !haskey(plugins, name)
            missing = waiting ? setdiff(keys(registry.runtime.fibers[registry.loader.instances[name]].dependencies), keys(plugins)) : ()
            reason = required ? "Required by the active harness." : waiting ? "Waiting for: $(join(missing, ", "))." : "Changes apply to subsequent runs and interface launches."
            (; id=string(name), metadata.name, metadata.description, metadata.category, enabled=!entry.disabled, required, reason)
        end
        (; components=sort(collect(entries); by=entry -> (entry.category, entry.name)), interactions=interactions(plugins), generation)
    end
end

function setcomponent!(controller::ComponentController, name::Symbol, enabled::Bool)
    enabled || name ∉ dependencies(ComponentController) || throw(ArgumentError("Required by the active harness."))
    setplugin!(controller.host.registry, name, enabled)
    componentcatalog(controller)
end

sessionstatus(::Nothing) = "Ready"
sessionstatus(handle::RunHandle) = uppercasefirst(string(runstate(handle)))
sessionrun(::Nothing) = nothing
sessionrun(handle::RunHandle) = string(handle.id)

function webstate(controller::ComponentController; workspace=nothing)
    state = hoststate(controller.host)
    sessions = map(session -> webconversation(state, session, workspace), conversations(state))
    plugins = state.agent.plugins
    model = state.agent.settings.model
    (; active=string(state.active), sessions, grouped=activitygrouped(Symbol(state.agent.settings.terminal.activity_style)), model=(id=model.model, protocol=string(model.protocol), thinking=model.thinking, fast=fastsettings(state.agent.settings)), tools=toolcatalog(state.agent.capabilities), screen=get(plugins, :screen, nothing) isa Screen, assets=get(plugins, :assets, nothing) isa Assets)
end

function webslot(state, session, workspace)
    session = visible(session)
    active = filter(handle -> !istaskdone(handle.task), get(state.pending, session.id, ()))
    handle = get(active, 1, get(state.runs, session.id, nothing))
    pending = Tuple(string(run.id) for run in active)
    id, entries = jsonview(session)
    files = Dict(index => attached for (index, event) in enumerate(events(session)) for attached in (attachments(event),) if !isempty(attached))
    display = workspace === nothing ? nothing : scene(workspace, session.id)
    (; id, title=webtitle(entries, id), events=entries, files, display, status=sessionstatus(handle), run=sessionrun(handle), pending)
end

function webchildren(state, id)
    run = get(state.runs, id, nothing)
    children = run === nothing ? () : lock(entries -> Tuple(values(entries)), run.children)
    sort!([child for child in children if haskey(state.runs, child.session) && state.runs[child.session].children === child.children]; by=child -> child.clock.scheduled)
end

webhistory(state, id) = haskey(state.sessions, id) ? state.sessions[id] : Session(state.agent.journal, id)

function webthreads(state, session, workspace, ancestors=())
    children = webchildren(state, session.id)
    inherited = Dict(child.session => length(child.initial.history) for child in children)
    completed = Dict(event.value.session => uppercasefirst(string(event.value.status)) for event in events(session) if event isa ActionResult{<:RunResult})
    path = (ancestors..., session.id)
    ids = setdiff(union([child.session for child in children], keys(completed)), path)
    map(ids) do id
        child = webhistory(state, id)
        slot = webslot(state, child, workspace)
        status = slot.run === nothing ? completed[id] : slot.status
        merge(slot, (; status, inherited=get(inherited, id, 0), threads=webthreads(state, child, workspace, path)))
    end
end

function descendants(turn)
    Iterators.flatmap(child -> Iterators.flatten(((child,), descendants(child))), get(turn, :threads, ()))
end

function webtargets(turns, peers)
    messages = ((; name="@$(messageid(i))", description=turn.title, value="@$(messageid(i))", id=turn.id, peer=false) for (i, turn) in enumerate(turns))
    threads = ((; name="@$(child.id)", description=child.status, value="@$(child.id)", id=child.id, peer=false) for turn in turns for child in descendants(turn))
    computers = ((; name="@$id", description=endpoint, value="@$id", id, peer=true) for (id, endpoint) in peers)
    collect(Iterators.flatten((threads, computers, messages)))
end

function webconversation(state, session, workspace)
    view = webslot(state, session, workspace)
    messages = [state.sessions[id] for id in messageids(session)]
    turns = [merge(webslot(state, message, workspace), (; threads=webthreads(state, message, workspace))) for message in messages]
    targets = webtargets(turns, meshpeers(computer(state.agent)))
    slots = Iterators.flatten((turns, Iterators.flatmap(descendants, turns)))
    pending = Tuple(Iterators.flatten((view.pending, (id for slot in slots for id in slot.pending))))
    status = isempty(turns) ? view.status : (isempty(pending) ? "Complete" : (any(slot -> slot.status == "Running", slots) ? "Running" : "Stopping"))
    history = collect(Event, Iterators.flatmap(events, Iterators.flatten(((session,), messages))))
    merge(view, (; turns, targets, pending, status, usage=usage(state.agent, history)))
end

function webstate(controller::ComponentController, selected::Symbol; workspace=nothing)
    snapshot = webstate(controller; workspace)
    any(session -> session.id == string(selected), snapshot.sessions) || throw(ArgumentError("Choose an existing session."))
    merge(snapshot, (; active=string(selected)))
end

function websubmit(host, selected, text::AbstractString, workspace, signal)
    parsed = parsecommand(hoststate(host).agent, text)
    Base.invokelatest(dispatchweb, host, selected, Val(parsed.name), parsed.argument, workspace, signal)
end

dispatchweb(host, selected, action, argument, workspace, signal) = dispatchcommand(host, selected, action, argument)
dispatchweb(host, selected, ::Val{:submit}, text, workspace, signal) = webprompt(host, selected, text, workspace, signal)
websubmit(host, selected, message::AttachedMessage, workspace, signal) = webprompt(host, selected, message, workspace, signal)

webturn(id, number) = "$id:$number"

struct WebReply{T}
    id::Symbol
    input::T
end

function enqueue!(host, state, chat, agent, reply::WebReply)
    history = webhistory(state, reply.id)
    source = get(state.runs, reply.id, history)
    number = count(event -> event isa UserMessage, events(history)) + 1
    pending = get(state.pending, reply.id, ())
    while any(run -> string(run.id) == webturn(reply.id, number), pending)
        number += 1
    end
    id = Symbol(webturn(reply.id, number))
    handle = submit(chatagent(agent, host, state, state.sessions[chat]), source, reply.input; id,
        observe=notice -> observehost(host, routed(notice, chat, reply.id)))
    WebReply(chat, handle)
end

websubmission(interface, reply::WebReply) = (; session=string(reply.id), run=webtrack(interface, reply.input))

function webprompt(host, selected, message, workspace, signal)
    state = hoststate(host)
    session = target(state, selected)
    input = UserMessage(message)
    address = match(r"^@(\S+)(?:\s|$)", eventtext(input))
    adapt = agent -> webagent(agent, workspace, session, signal)
    if isnothing(address)
        submit(host, session, input; client=WEB_CLIENT[], adapt)
    else
        targets = webconversation(state, state.sessions[session], nothing).targets
        matches = filter(item -> lowercase(item.name) == lowercase("@$(address[1])"), targets)
        if length(matches) != 1
            InvalidCommand("Choose a unique thread or connected computer with @.")
        elseif only(matches).peer
            enqueue!(host, session, PeerMessage(only(matches).id, ChatMessage(input)), identity; client=WEB_CLIENT[])
        else
            enqueue!(host, session, WebReply(Symbol(only(matches).id), input), adapt; client=WEB_CLIENT[])
        end
    end
end

function dispatchweb(host, selected, ::Val{Symbol("reset-ui")}, argument, workspace, signal)
    state = hoststate(host)
    session = state.sessions[target(state, selected)]
    reset!(workspace, session.id, messageids(session))
    signal(session.id)
    "Workspace reset."
end

function webfindasset(harness, workspace, id, uuid)
    state = hoststate(harness)
    session = get(state.sessions, id, Session(id))
    slots = Iterators.flatten(((id,), messageids(session)))
    assets = Iterators.flatten(Iterators.flatten((visualassets(state.sessions[slot]), attachments(state.sessions[slot]), outputassets(scene(workspace, slot))) for slot in slots if haskey(state.sessions, slot)))
    found = Iterators.filter(asset -> asset.id == uuid, assets)
    firstitem = iterate(found)
    firstitem === nothing ? nothing : first(firstitem)
end

webservice(harness, ::Val{Name}) where Name = get(pluginprofile(harness.registry).plugins, Name, nothing)
webservice(harness, ::Val{:access}) = harness.state.value[].access
webservice(harness, ::Val{:theme}) = palette(hoststate(harness).agent.settings)

function serveweb(harness::Host; controller=ComponentController(harness), events=nothing, options...)
    requireplugins(hoststate(harness).agent.plugins, dependencies(ComponentController))
    activity!(harness)
    stream = events === nothing ? subscribe(harness) : events
    workspace = WebWorkspace()
    signal = session -> publishhost(harness, Notice(session, :display, :workspace, nothing))
    submit = payload -> websubmit(harness, nothing, payload, workspace, signal)
    voice = (open, session, client) -> withvoice(open, harness, session, client, agent -> webagent(agent, workspace, session, signal))
    targeted = (; host=harness, voice, submit=(session, payload) -> websubmit(harness, session, payload, workspace, signal), snapshot=session -> webstate(controller, session; workspace),
        asset=(session, id) -> webfindasset(harness, workspace, session, id), exists=session -> haskey(hoststate(harness).sessions, session), chat=session -> owner(harness, session))
    adapter = hoststate(harness).agent.plugins.web
    service = name -> webservice(harness, Val(name))
    monitoring = adapter === serveweb ? (; on_incident=repairsink(harness)) : (;)
    server = Base.invokelatest(adapter, submit; events=stream, snapshot=() -> webstate(controller; workspace), catalogue=() -> componentcatalog(controller), configure=(name, enabled) -> setcomponent!(controller, name, enabled), targeted, service, monitoring..., options...)
    Threads.@spawn begin
        wait(server)
        events === nothing && unsubscribe!(harness, stream)
    end
    server
end
