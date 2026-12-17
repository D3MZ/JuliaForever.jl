include("controls.jl")
include("accounts.jl")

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
@nospecializeinfer pluginmetadata(loader, @nospecialize(config), @nospecialize(entries), name) = haskey(entries, name) ? entries[name].metadata : pluginmetadata(name)

dependencies(::Type{ComponentController}) = (dependencies(Host)..., dependencies(Web)..., :web)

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
    setplugin!(controller.host.registry, name, enabled)
    componentcatalog(controller)
end

sessionstatus(::Nothing) = "Ready"
sessionstatus(handle::RunHandle) = uppercasefirst(string(runstate(handle)))
sessionrun(::Nothing) = nothing
sessionrun(handle::RunHandle) = string(handle.id)

function webcomposer(agent)
    model = agent.settings.model
    selection = (id=model.model, protocol=string(model.protocol), provider=providerlabel(Val(model.protocol)), login=needslogin(agent), reasoning=supportsreasoning(model), thinking=model.thinking, fast=fastsettings(agent.settings))
    (; model=selection, assets=get(agent.plugins, :assets, nothing) isa Assets)
end

function webstate(controller::ComponentController, selected=nothing; workspace=nothing)
    state = hoststate(controller.host)
    sessions = (webconversation(state, session, workspace) for session in conversations(state))
    agent = state.agent
    (; active=string(target(state, selected)), sessions, grouped=activitygrouped(Symbol(agent.settings.terminal.activity_style)), webcomposer(agent)..., tools=toolcatalog(agent.capabilities), screen=get(agent.plugins, :screen, nothing) isa Screen)
end

function webslot(state, session, workspace)
    session = visible(session)
    active = collect(pending(state, session.id))
    handle = get(active, 1, latest(state, session.id))
    ids = [string(run.id) for run in active]
    id, entries = jsonview(session)
    files = Dict(index => attached for (index, event) in enumerate(events(session)) for attached in (attachments(event),) if !isempty(attached))
    display = workspace === nothing ? nothing : scene(workspace, session.id)
    (; id, title=webtitle(entries, id), events=entries, files, display, status=sessionstatus(handle), run=sessionrun(handle), pending=ids, usage=usage(state.agent, session.history))
end

function webthread(state, thread, workspace)
    slot = webslot(state, thread.session, workspace)
    status = slot.run === nothing ? thread.status : slot.status
    children = [webthread(state, child, workspace) for child in thread.children]
    merge(slot, (; status, thread.inherited, threads=children))
end

webthreads(state, session, workspace) = [webthread(state, child, workspace) for child in threads(state, session)]

function descendants(turn)
    Iterators.flatmap(child -> Iterators.flatten(((child,), descendants(child))), get(turn, :threads, ()))
end

function webtarget(index, id, title, usage)
    name = "@$(messageid(index))"
    (; name, description=title, value=name, id, peer=false, usage)
end

function webtargets(turns, peers)
    messages = (webtarget(i, turn.id, turn.title, turn.usage) for (i, turn) in enumerate(turns))
    threads = ((; name=workername(child.id), description=child.status, value=workername(child.id), id=child.id, peer=false) for turn in turns for child in descendants(turn))
    computers = ((; name="@$id", description=endpoint, value="@$id", id, peer=true) for (id, endpoint) in peers)
    collect(Iterators.flatten((threads, computers, messages)))
end

function webconversation(state, session, workspace)
    view = webslot(state, session, workspace)
    prompts = messages(state, session)
    turns = [merge(webslot(state, message, workspace), (; threads=webthreads(state, message, workspace))) for message in prompts]
    targets = webtargets(turns, meshpeers(computer(state.agent)))
    slots = Iterators.flatten((turns, Iterators.flatmap(descendants, turns)))
    pending = collect(String, Iterators.flatten((view.pending, (id for slot in slots for id in slot.pending))))
    status = isempty(turns) ? view.status : (isempty(pending) ? "Complete" : (any(slot -> slot.status == "Running", slots) ? "Running" : "Stopping"))
    total = foldl(turns; init=view.usage) do sum, turn
        (; map(+, totals(sum), totals(turn.usage))..., cost=addcost(sum.cost, turn.usage.cost))
    end
    merge(view, (; turns, targets, pending, status, usage=total))
end

# The projection and the feed cursor are captured together. HTML generation never
# holds the producer lock, and a turn cannot observe a newer token mid-render.
function turnchanges(interface, selected, events, revision)
    state = hoststate(interface.targeted.host)
    chat = Symbol(selected)
    ids = unique(Symbol(event.session) for event in events)
    # Cost and usage arrive separately. Neither changes the timeline's rendering type.
    fields = (:session, :source, :status, :streaming, :rows, :cards, :groups, :clocks, :labels)
    views = [interface.projections[id][fields] for id in ids]
    root = state.sessions[chat]
    firstevent = get(root.history, 1, nothing)
    linked(view) = owner(state, view.session) === chat && isempty(branches(state, view.session)) && !any(event -> event isa ActionResult{<:RunResult}, view.source.history)
    if firstevent isa MessageRef && all(linked, views)
        started = Set(Symbol(event.session) for event in events if event.kind == "started" && event.session == event.run)
        page = pagechanges(interface, selected, revision)
        running = interface.projections[chat].running
        title = webtitle(SessionEvents(state.sessions[firstevent.id]), selected)
        workspace = interface.targeted.workspace
        panels = scene(workspace, chat).panels
        turns = [(; view, display=scene(workspace, view.session)) for view in views]
        function render(active, cursor)
            grouped = activitygrouped(Symbol(state.agent.settings.terminal.activity_style))
            updates = map(turns) do turn
                view = turn.view
                id, entries = jsonview(view.source)
                session = (; id, events=entries, activity=view, turn.display, view.status, view.streaming)
                timeline = webtimeline(session, panels, active, grouped)
                (; id, title=webtitle(entries, id), timeline, usage=usage(state.agent, view.source.history))
            end
            # Only new submissions acquire a message number. Use the journal's
            # order, not the order in which concurrent workers happened to start.
            targets = if isempty(started)
                ()
            else
                fresh = Dict(Symbol(update.id) => update for update in updates if Symbol(update.id) in started)
                [webtarget(i, fresh[id].id, fresh[id].title, fresh[id].usage) for (i, id) in enumerate(messageids(root)) if id in started]
            end
            status = iszero(running) ? "Complete" : "Running"
            session = html(websession((; id=active, title, status), active))
            (; active, cursor, title, updates, targets, session, running=running > 0, announcement=runlabel(status, running), now_ms=time_ns() ÷ 10^6, page...)
        end
    end
end

dispatchcommand(host, selected, action, argument, workspace::WebWorkspace, signal) = dispatchcommand(host, selected, action, argument)
dispatchcommand(host, selected, ::Val{:submit}, text, workspace::WebWorkspace, signal) = webprompt(host, selected, text, workspace, signal)
submit(host::Host, selected, message::AttachedMessage, workspace::WebWorkspace, signal) = webprompt(host, selected, message, workspace, signal)

websubmission(interface, reply::ThreadReply) = (; session=string(reply.id), run=webtrack(interface, reply.input))

function webprompt(host, selected, message, workspace, signal)
    session = target(hoststate(host), selected)
    adapt = agent -> webagent(agent, workspace, session, signal)
    dispatchprompt(host, session, ChatMessage(UserMessage(message)), adapt, WEB_CLIENT[])
end

function dispatchcommand(host, selected, ::Val{Symbol("reset-ui")}, argument, workspace::WebWorkspace, signal)
    state = hoststate(host)
    session = state.sessions[target(state, selected)]
    reset!(workspace, session.id, messageids(session))
    signal(session.id)
    "Workspace reset."
end

function webfindasset(harness, workspace, id, uuid)
    state = hoststate(harness)
    session = get(state.sessions, id, Session(id))
    assets = Iterators.flatten(Iterators.flatten((visualassets(state.sessions[slot]), attachments(state.sessions[slot]), outputassets(scene(workspace, slot))) for slot in slots(session) if haskey(state.sessions, slot)))
    found = Iterators.filter(asset -> asset.id == uuid, assets)
    firstitem = iterate(found)
    firstitem === nothing ? nothing : first(firstitem)
end

webservice(harness, ::Val{Name}) where Name = get(pluginprofile(harness.registry).plugins, Name, nothing)
webservice(harness, ::Val{:access}) = harness.state.value[].access
webservice(harness, ::Val{:theme}) = palette(hoststate(harness).agent.settings)

function serveweb(harness::Host; controller=ComponentController(harness), events=nothing, options...)
    activity!(harness)
    stream = events === nothing ? subscribe(harness) : events
    workspace = WebWorkspace()
    signal = session -> publishhost!(harness, Notice(session, :display, :workspace, nothing))
    send = (session, payload) -> submit(harness, session, payload, workspace, signal)
    voice = (open, session, client) -> withvoice(open, harness, session, client, agent -> webagent(agent, workspace, session, signal))
    targeted = (; host=harness, workspace, voice, submit=send, snapshot=session -> webstate(controller, session; workspace),
        asset=(session, id) -> webfindasset(harness, workspace, session, id), exists=session -> haskey(hoststate(harness).sessions, session), chat=session -> owner(harness, session))
    adapter = hoststate(harness).agent.plugins.web
    service = name -> webservice(harness, Val(name))
    monitoring = adapter === serveweb ? (; on_incident=repairsink(harness), settings=settings(harness).web, notebook=service(:notebook)) : (;)
    server = withincidents(repairsink(harness)) do
        Base.invokelatest(adapter, Fix1(send, nothing); events=stream, snapshot=() -> webstate(controller; workspace), catalogue=() -> componentcatalog(controller), configure=(name, enabled) -> setcomponent!(controller, name, enabled), targeted, service, monitoring..., options...)
    end
    Threads.@spawn begin
        wait(server)
        events === nothing && unsubscribe!(harness, stream)
    end
    server
end
