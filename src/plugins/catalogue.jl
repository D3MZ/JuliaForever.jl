struct DisabledCapability
    name::Symbol
end

(capability::DisabledCapability)(arguments...; options...) = (; unavailable=true, component=string(capability.name), message="$(capability.name) is disabled for this run.")

const REQUIREDROLES = (:policy, :context, :provider, :authentication, :tools, :journal, :limits, :configuration, :keybindings, :commands, :web)
const COMPONENTINFO = (
    policy=(name="Run policy", description="Choose the next actions for an agent.", category="Core"),
    context=(name="Context", description="Build model context from session history.", category="Core"),
    compaction=(name="Compaction", description="Compact model context without discarding journal history.", category="Core"),
    provider=(name="Model provider", description="Encode requests and stream model responses.", category="Core"),
    authentication=(name="Authentication", description="Supply credentials to the selected provider.", category="Core"),
    tools=(name="Tool routing", description="Resolve tool calls to component operations.", category="Core"),
    image_generation=(name="Image generation", description="Generate a PNG using the Codex sign-in.", category="Tools", tools=(:generate_image,)),
    dictation=(name="Dictation", description="Transcribe speech into an editable draft.", category="Interfaces"),
    live_voice=(name="Live voice", description="Open a separate realtime audio conversation.", category="Interfaces"),
    screen=(name="Screen", description="Let the agent display inline output or mount a workspace view.", category="Interfaces"),
    assets=(name="Attachments", description="Store sent files and workspace media as session assets.", category="Interfaces"),
    code=(name="Julia workspace", description="Evaluate Julia in a persistent session workspace.", category="Tools", tools=(:julia,)),
    files=(name="Files", description="Read, write, list, and search workspace files.", category="Tools", tools=(:read, :write, :list, :search)),
    shell=(name="Shell", description="Run commands in the workspace.", category="Tools", tools=(:shell,)),
    journal=(name="Session history", description="Commit and restore conversation history.", category="Core"),
    logging=(name="Event logging", description="Record run, model, tool and terminal diagnostics.", category="Observability"),
    skills=(name="Skills", description="Load selected instruction resources.", category="Tools"),
    spawn=(name="Agents", description="Start independent agents and retrieve their results.", category="Tools", tools=(:spawn, :agentresult, :agents)),
    usage=(name="Usage", description="Project provider-reported tokens and configured costs.", category="Observability"),
    limits=(name="Execution limits", description="Enforce configured turn and token limits.", category="Core"),
    configuration=(name="Configuration", description="Compose defaults, profiles, and overrides.", category="Core"),
    keybindings=(name="Key bindings", description="Map input keys to semantic actions.", category="Core"),
    commands=(name="Commands", description="Parse session, model, and control commands.", category="Core"),
    terminal=(name="Terminal", description="Launch the interactive terminal interface.", category="Interfaces"),
    web=(name="Web", description="Present this browser interface and HTTP API.", category="Interfaces"),
    cli=(name="Command line", description="Launch line-oriented input and output.", category="Interfaces"),
)

disabledcallback(::Val{Name}) where Name = DisabledCapability(Name)
disabledcallback(::Val{:compaction}) = nothing
disabledcallback(::Val{:logging}) = Returns(nothing)
disabledcallback(::Val{:skills}) = Returns(())
disabledcallback(::Val{:usage}) = Returns(merge(EMPTYUSAGE, (; cost=nothing)))

struct ComponentController{M}
    host::Host
    metadata::M
    state::Base.Lockable{Base.RefValue{NamedTuple},ReentrantLock}
end

function ComponentController(host::Host; metadata=(;))
    tools = hoststate(host).agent.settings.tools
    state = (; disabled=Dict{Symbol,NamedTuple}(), hidden=Set{Symbol}(), tools)
    ComponentController(host, merge(COMPONENTINFO, metadata), Base.Lockable(Ref{NamedTuple}(state)))
end

componentinfo(controller, name) = merge((name=titlecase(replace(string(name), '_' => ' ')), description="Registered $name capability.", category="Extensions", tools=()), get(controller.metadata, name, (;)))

function synccomponents!(controller)
    lock(controller.host.state) do hostvalue
        lock(controller.state) do value
            (; disabled, hidden, tools) = value[]
            (; plugins, generation) = pluginprofile(controller.host.registry)
            agent = hostvalue[].agent
            filter!(entry -> get(plugins, first(entry), nothing) === last(entry).fallback, disabled)
            omitted = Set(Iterators.flatten(componentinfo(controller, name).tools for name in keys(disabled)))
            tools = merge((; (name => tool for (name, tool) in pairs(tools) if name in hidden || name in omitted)...), agent.settings.tools)
            settings = merge(agent.settings, (; tools=(; (name => tool for (name, tool) in pairs(tools) if name ∉ omitted)...)))
            (plugins === agent.plugins && settings === agent.settings) || (hostvalue[] = merge(hostvalue[], (; agent=AgentSpec(plugins, settings))))
            value[] = (; tools, hidden=omitted, disabled)
            (; plugins, disabled=Set(keys(disabled)), generation)
        end
    end
end

function componentcatalog(controller::ComponentController)
    snapshot = synccomponents!(controller)
    entries = map(keys(snapshot.plugins)) do name
        metadata = componentinfo(controller, name)
        required = name ∈ REQUIREDROLES
        (; id=string(name), metadata.name, metadata.description, metadata.category, enabled=name ∉ snapshot.disabled, required, reason=required ? "Required by the active harness." : "Changes apply to subsequent runs and interface launches.")
    end
    (; components=sort(collect(entries); by=entry -> (entry.category, entry.name)), interactions=interactions(snapshot.plugins), snapshot.generation)
end

function setcomponent!(controller::ComponentController, name::Symbol, enabled::Bool)
    lock(controller.host.state) do _
        synccomponents!(controller)
        lock(controller.state) do value
            disabled = value[].disabled
            registry = controller.host.registry
            saved = pluginprofile(registry).plugins[name]
            enabled || name ∉ REQUIREDROLES || throw(ArgumentError("Required by the active harness."))
            enabled == !haskey(disabled, name) && return nothing
            fallback = enabled ? disabled[name].saved : disabledcallback(Val(name))
            updateplugins!(registry, (; name => fallback))
            enabled ? delete!(disabled, name) : (disabled[name] = (; saved, fallback))
        end
        componentcatalog(controller)
    end
end

sessionhandle(state, id) = get(filter(handle -> !istaskdone(handle.task), get(state.pending, id, ())), 1, get(state.runs, id, nothing))
sessionstatus(state, session) = sessionstatus(sessionhandle(state, session.id))
sessionstatus(::Nothing) = "Ready"
sessionstatus(handle::RunHandle) = istaskfailed(handle.task) ? "Failed" : (all(signal[] for signal in handle.control) ? (istaskdone(handle.task) ? "Complete" : "Running") : (istaskdone(handle.task) ? "Stopped" : "Stopping"))
sessionrun(::Nothing) = nothing
sessionrun(handle::RunHandle) = string(handle.id)

websources(state, ::Nothing) = sort!([session for session in values(state.sessions) if owner(state, session.id) === session.id]; by=session -> string(session.id))
websources(state, session::Symbol) = (state.sessions[session],)

function webstate(controller::ComponentController; workspace=nothing, scope=nothing)
    synccomponents!(controller)
    state = hoststate(controller.host)
    sessions = map(session -> webconversation(state, session, workspace), websources(state, scope))
    plugins = state.agent.plugins
    model = state.agent.settings.model
    (; active=string(something(scope, state.active)), sessions, model=(id=model.model, protocol=string(model.protocol), thinking=model.thinking, fast=fastsettings(state.agent.settings)), tools=toolcatalog(state.agent.settings.tools), screen=get(plugins, :screen, nothing) isa Screen, assets=get(plugins, :assets, nothing) isa Assets)
end

function webslot(state, session, workspace)
    session = visible(session)
    pending = Tuple(string(handle.id) for handle in get(state.pending, session.id, ()) if !istaskdone(handle.task))
    id, events = jsonview(session)
    files = Dict(index => attachments(event) for (index, event) in enumerate(session.history) if !isempty(attachments(event)))
    display = workspace === nothing ? nothing : scene(workspace, session.id)
    (; id, title=webtitle(events, id), events, files, display, status=sessionstatus(state, session), run=sessionrun(sessionhandle(state, session.id)), pending)
end

function webconversation(state, session, workspace)
    view = webslot(state, session, workspace)
    messages = [state.sessions[id] for id in messageids(session)]
    turns = [webslot(state, message, workspace) for message in messages]
    pending = Tuple(Iterators.flatten((view.pending, (id for turn in turns for id in turn.pending))))
    status = isempty(turns) ? view.status : (isempty(pending) ? "Complete" : (any(turn -> turn.status == "Running", turns) ? "Running" : "Stopping"))
    history = Tuple(Iterators.flatten((session.history, (event for message in messages for event in message.history))))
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
    submit(host, session, UserMessage(message); adapt=agent -> webagent(agent, workspace, session, signal))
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
    assets = Iterators.flatten(Iterators.flatten((attachments(state.sessions[slot]), outputassets(scene(workspace, slot))) for slot in slots if haskey(state.sessions, slot)))
    found = Iterators.filter(asset -> asset.id == uuid, assets)
    firstitem = iterate(found)
    firstitem === nothing ? nothing : first(firstitem)
end

function webscoped(controller, session, workspace)
    state = webstate(controller; workspace, scope=session)
    available = interactions(hoststate(controller.host).agent.plugins)
    merge(state, (; components=(), interactions=filter(action -> action.id == "dictation", available)))
end

pairedsubmit(host, session, message::AttachedMessage, workspace, signal) = webprompt(host, session, message, workspace, signal)
function pairedsubmit(host, session, text::AbstractString, workspace, signal)
    parsed = parsecommand(hoststate(host).agent, text)
    parsed.name in (:submit, :cancel) || throw(ArgumentError("This link only allows messages and stopping a run."))
    Base.invokelatest(dispatchweb, host, session, Val(parsed.name), parsed.argument, workspace, signal)
end

webservice(harness, ::Val{Name}) where Name = get(pluginprofile(harness.registry).plugins, Name, nothing)
webservice(harness, ::Val{:theme}) = palette(hoststate(harness).agent.settings)

function serveweb(harness::Host; controller=ComponentController(harness), events=nothing, pairing=nothing, options...)
    stream = events === nothing ? subscribe(harness) : events
    workspace = WebWorkspace()
    signal = session -> publishhost(harness, Notice(session, :display, :workspace, nothing))
    submit = payload -> websubmit(harness, nothing, payload, workspace, signal)
    targeted = (; submit=(session, payload) -> websubmit(harness, session, payload, workspace, signal), snapshot=session -> webstate(controller, session; workspace),
        scoped=session -> webscoped(controller, session, workspace), paired=(session, payload) -> pairedsubmit(harness, session, payload, workspace, signal),
        asset=(session, id) -> webfindasset(harness, workspace, session, id), exists=session -> haskey(hoststate(harness).sessions, session), chat=session -> owner(harness, session))
    # A replacement web adapter need not implement the pairing boundary.
    adapter = pairing === nothing ? hoststate(harness).agent.plugins.web : serveweb
    paired = pairing === nothing ? (;) : (; pairing)
    service = name -> webservice(harness, Val(name))
    server = Base.invokelatest(adapter, submit; events=stream, snapshot=() -> webstate(controller; workspace), catalogue=() -> componentcatalog(controller), configure=(name, enabled) -> setcomponent!(controller, name, enabled), targeted, service, paired..., options...)
    Threads.@spawn begin
        wait(server)
        events === nothing && unsubscribe!(harness, stream)
    end
    server
end
