include("controls.jl")

webrequirements() = (:web,)

struct ComponentController{M}
    host::Host
    metadata::M
end

ComponentController(host::Host; metadata=(;)) = ComponentController(host, metadata)

function componentinfo(controller, entries, name)
    defaults = (name=titlecase(replace(string(name), '_' => ' ')), description="Registered $name capability.", category="Extensions", tools=())
    merge(defaults, pluginmetadata(get(entries, name, nothing)), get(controller.metadata, name, (;)))
end

componententries(settings) = merge(BUILTINENTRIES, get(settings, :pluginentries, (;)))
controllerrequirements() = (runrequirements()..., hostrequirements()..., settingsrequirements()..., webrequirements()...)

function componentcatalog(controller::ComponentController)
    lock(controller.host.state) do hostvalue
        (; plugins, disabled, generation) = registrystate(controller.host.registry)
        definitions = componententries(hostvalue[].agent.settings)
        requiredroles = controllerrequirements()
        entries = map(keys(plugins)) do name
            metadata = componentinfo(controller, definitions, name)
            required = name ∈ requiredroles
            (; id=string(name), metadata.name, metadata.description, metadata.category, enabled=!haskey(disabled, name), required, reason=required ? "Required by the active harness." : "Changes apply to subsequent runs and interface launches.")
        end
        (; components=sort(collect(entries); by=entry -> (entry.category, entry.name)), interactions=interactions(plugins), generation)
    end
end

function setcomponent!(controller::ComponentController, name::Symbol, enabled::Bool)
    enabled || name ∉ controllerrequirements() || throw(ArgumentError("Required by the active harness."))
    lock(controller.host.state) do value
        entries = componententries(value[].agent.settings)
        metadata = componentinfo(controller, entries, name)
        entry = get(entries, name, nothing)
        setplugin!(controller.host.registry, name, enabled, (metadata.tools..., ownedtools(entry)...))
    end
    componentcatalog(controller)
end

sessionhandle(state, id) = get(filter(handle -> !istaskdone(handle.task), get(state.pending, id, ())), 1, get(state.runs, id, nothing))
sessionstatus(state, session) = sessionstatus(sessionhandle(state, session.id))
sessionstatus(::Nothing) = "Ready"
sessionstatus(handle::RunHandle) = istaskfailed(handle.task) ? "Failed" : (all(signal[] for signal in handle.control) ? (istaskdone(handle.task) ? "Complete" : "Running") : (istaskdone(handle.task) ? "Stopped" : "Stopping"))
sessionrun(::Nothing) = nothing
sessionrun(handle::RunHandle) = string(handle.id)

websources(state) = sort!([session for session in values(state.sessions) if owner(state, session.id) === session.id]; by=session -> string(session.id))

function webstate(controller::ComponentController; workspace=nothing)
    state = hoststate(controller.host)
    sessions = map(session -> webconversation(state, session, workspace), websources(state))
    plugins = state.agent.plugins
    model = state.agent.settings.model
    (; active=string(state.active), sessions, model=(id=model.model, protocol=string(model.protocol), thinking=model.thinking, fast=fastsettings(state.agent.settings)), tools=toolcatalog(chattools(plugins, state.agent.settings.tools)), screen=get(plugins, :screen, nothing) isa Screen, assets=get(plugins, :assets, nothing) isa Assets)
end

function webslot(state, session, workspace)
    session = visible(session)
    pending = Tuple(string(handle.id) for handle in get(state.pending, session.id, ()) if !istaskdone(handle.task))
    id, events = jsonview(session)
    files = Dict(index => attached for index in 1:length(session.history) for attached in (attachments(session.history[index]),) if !isempty(attached))
    display = workspace === nothing ? nothing : scene(workspace, session.id)
    (; id, title=webtitle(events, id), events, files, display, status=sessionstatus(state, session), run=sessionrun(sessionhandle(state, session.id)), pending)
end

function webconversation(state, session, workspace)
    view = webslot(state, session, workspace)
    messages = [state.sessions[id] for id in messageids(session)]
    turns = [webslot(state, message, workspace) for message in messages]
    pending = Tuple(Iterators.flatten((view.pending, (id for turn in turns for id in turn.pending))))
    status = isempty(turns) ? view.status : (isempty(pending) ? "Complete" : (any(turn -> turn.status == "Running", turns) ? "Running" : "Stopping"))
    history = Event[source.history[index] for source in Iterators.flatten(((session,), messages)) for index in 1:length(source.history)]
    usage = state.agent.plugins.usage((; history, prices=state.agent.settings.prices))
    merge(view, (; turns, pending, status, usage))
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

function webprompt(host, selected, message, workspace, signal)
    session = target(hoststate(host), selected)
    submit(host, session, UserMessage(message); client=WEB_CLIENT[], adapt=agent -> webagent(agent, workspace, session, signal))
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
    requireplugins(hoststate(harness).agent.plugins, webrequirements())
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
