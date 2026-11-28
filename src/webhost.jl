struct DisabledCapability
    name::Symbol
end

(capability::DisabledCapability)(arguments...; options...) = (; unavailable=true, component=string(capability.name), message="$(capability.name) is disabled for this run.")

const REQUIREDROLES = (:policy, :context, :provider, :authentication, :tools, :journal, :limits, :configuration, :keybindings, :commands, :web)
const COMPONENTINFO = (
    policy=(name="Run policy", description="Choose the next actions for an agent.", category="Core"),
    context=(name="Context", description="Build model context from session history.", category="Core"),
    provider=(name="Model provider", description="Encode requests and stream model responses.", category="Core"),
    authentication=(name="Authentication", description="Supply credentials to the selected provider.", category="Core"),
    tools=(name="Tool routing", description="Resolve tool calls to component operations.", category="Core"),
    code=(name="Julia workspace", description="Evaluate Julia in a persistent session workspace.", category="Tools", tools=(:julia,)),
    files=(name="Files", description="Read, write, list, and search workspace files.", category="Tools", tools=(:read, :write, :list, :search)),
    shell=(name="Shell", description="Run commands in the workspace.", category="Tools", tools=(:shell,)),
    journal=(name="Session history", description="Commit and restore conversation history.", category="Core"),
    logging=(name="Event logging", description="Write diagnostic events to the Julia logger.", category="Observability"),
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
disabledcallback(::Val{:logging}) = Returns(nothing)
disabledcallback(::Val{:skills}) = Returns(())
disabledcallback(::Val{:usage}) = Returns(merge(EMPTYUSAGE, (; cost=nothing)))

struct ComponentController{M}
    host::Host
    runtime::Components.Runtime
    metadata::M
    state::Base.Lockable{Base.RefValue{NamedTuple},ReentrantLock}
end

function ComponentController(host::Host; runtime=nothing, metadata=(;))
    agent = hoststate(host).agent
    registry = something(runtime, Components.Runtime())
    registered = Set(last(key) for key in Components.snapshot(registry).registered if first(key) == ())
    additions = (; (name => callback for (name, callback) in pairs(agent.plugins) if name ∉ registered)...)
    Components.register!(registry, components(additions)...)
    state = (; disabled=Set{Symbol}(), saved=Dict{Symbol,Any}(), fallbacks=Dict{Symbol,Any}(), hidden=Set{Symbol}(), tools=agent.settings.tools, installed=agent.plugins, generation=-1)
    ComponentController(host, registry, merge(COMPONENTINFO, metadata), Base.Lockable(Ref{NamedTuple}(state)))
end

componentinfo(controller, name) = merge((name=titlecase(replace(string(name), '_' => ' ')), description="Registered $name capability.", category="Extensions", tools=()), get(controller.metadata, name, (;)))

function registryplugins(controller)
    names = Tuple(last(key) for key in Components.snapshot(controller.runtime).registered if first(key) == ())
    pluginvalues(controller.runtime, names)
end

omittedtools(controller, state) = Set(Iterators.flatten(componentinfo(controller, name).tools for name in state.disabled))
profilechanges(previous, proposed) = (; (name => callback for (name, callback) in pairs(proposed) if get(previous, name, nothing) !== callback)...)

function reconcileprofile(previous, host, registry)
    removed = setdiff(keys(previous), keys(host)) ∪ setdiff(keys(previous), keys(registry))
    unchanged = (; (name => callback for (name, callback) in pairs(previous) if name ∉ removed)...)
    merge(unchanged, profilechanges(previous, host), profilechanges(previous, registry))
end

function syncprofile!(runtime, previous, proposed)
    changed = profilechanges(previous, proposed)
    removed = setdiff(keys(previous), keys(proposed)) ∪ (keys(changed) ∩ keys(previous))
    isempty(changed) && isempty(removed) || Components.reconfigure!(runtime, components(changed); remove=Tuple(((), name) for name in removed))
end

function synccomponents!(controller)
    lock(controller.host.state) do hostvalue
        lock(controller.state) do value
            state = value[]
            registered = registryplugins(controller)
            agent = hostvalue[].agent
            plugins = reconcileprofile(state.installed, agent.plugins, registered)
            syncprofile!(controller.runtime, registered, plugins)
            restored = Set(name for name in state.disabled if !haskey(plugins, name) || plugins[name] !== state.fallbacks[name])
            setdiff!(state.disabled, restored)
            omitted = omittedtools(controller, state)
            retained = (; (name => tool for (name, tool) in pairs(state.tools) if name ∈ (state.hidden ∪ omitted))...)
            tools = merge(retained, agent.settings.tools)
            state = merge(state, (; tools, hidden=omitted, installed=plugins, generation=Components.snapshot(controller.runtime).generation))
            settings = merge(agent.settings, (; tools=(; (name => tool for (name, tool) in pairs(tools) if name ∉ omitted)...)))
            (plugins === agent.plugins && settings === agent.settings) || install!(controller.host, AgentSpec(plugins, settings))
            value[] = state
            (; plugins, state)
        end
    end
end

function componentcatalog(controller::ComponentController)
    snapshot = synccomponents!(controller)
    entries = map(keys(snapshot.plugins)) do name
        metadata = componentinfo(controller, name)
        required = name ∈ REQUIREDROLES
        (; id=string(name), metadata.name, metadata.description, metadata.category, enabled=name ∉ snapshot.state.disabled, required, reason=required ? "Required by the active harness." : "Changes apply to subsequent runs and interface launches.")
    end
    (; components=sort(collect(entries); by=entry -> (entry.category, entry.name)), generation=snapshot.state.generation)
end

function setcomponent!(controller::ComponentController, name::Symbol, enabled::Bool)
    synccomponents!(controller)
    lock(controller.state) do value
        state = value[]
        plugins = registryplugins(controller)
        haskey(plugins, name) || throw(KeyError(name))
        enabled || name ∉ REQUIREDROLES || throw(ArgumentError("Required by the active harness."))
        enabled == (name ∉ state.disabled) && return nothing
        callback = componentcallback!(state, name, enabled, plugins[name])
        Components.replace!(controller.runtime, only(components(NamedTuple{(name,)}((callback,)))))
    end
    componentcatalog(controller)
end

function componentcallback!(state, name, enabled::Bool, callback)
    componentcallback!(state, name, Val(enabled), callback)
end

function componentcallback!(state, name, ::Val{false}, callback)
    state.saved[name] = callback
    state.fallbacks[name] = disabledcallback(Val(name))
    push!(state.disabled, name)
    state.fallbacks[name]
end

function componentcallback!(state, name, ::Val{true}, callback)
    delete!(state.disabled, name)
    pop!(state.saved, name)
end

sessionhandle(state, id) = get(filter(handle -> !istaskdone(handle.task), get(state.pending, id, ())), 1, get(state.runs, id, nothing))
sessionstatus(state, session) = sessionstatus(sessionhandle(state, session.id))
sessionstatus(::Nothing) = "Ready"
sessionstatus(handle::RunHandle) = all(signal[] for signal in handle.control) ? (istaskdone(handle.task) ? "Complete" : "Running") : (istaskdone(handle.task) ? "Stopped" : "Stopping")
sessionrun(::Nothing) = nothing
sessionrun(handle::RunHandle) = string(handle.id)
sessiontitle(session) = get([first(split(string(event.content), '\n')) for event in session.history if event isa UserMessage], 1, string(session.id))

function webstate(controller::ComponentController)
    synccomponents!(controller)
    state = hoststate(controller.host)
    sessions = map(sort(collect(values(state.sessions)); by=session -> string(session.id))) do session
        pending = Tuple(string(handle.id) for handle in get(state.pending, session.id, ()) if !istaskdone(handle.task))
        (; id=string(session.id), title=sessiontitle(session), events=jsonview(session).events, status=sessionstatus(state, session), run=sessionrun(sessionhandle(state, session.id)), pending, usage=state.agent.plugins.usage((; history=session.history, prices=state.agent.settings.prices)))
    end
    model = state.agent.settings.model
    (; active=string(state.active), sessions, model=(id=model.model, protocol=string(model.protocol)), tools=toolcatalog(state.agent.settings.tools))
end

function webstate(controller::ComponentController, selected::Symbol)
    snapshot = webstate(controller)
    any(session -> session.id == string(selected), snapshot.sessions) || throw(ArgumentError("Choose an existing session."))
    merge(snapshot, (; active=string(selected)))
end

function withsession(operation, host::Host, selected::Symbol)
    lock(host.state) do value
        selected ∈ keys(value[].sessions) || throw(ArgumentError("Choose an existing session."))
        previous = value[].active
        value[] = merge(value[], (; active=selected))
        try
            operation()
        finally
            value[] = merge(value[], (; active=previous))
        end
    end
end

submit(host::Host, selected::Symbol, text::AbstractString) = withsession(() -> submit(host, text), host, selected)

validatewebcommand(state, ::Val, argument) = nothing
validatewebcommand(state, ::Val{:switch}, argument) = Symbol(argument) ∈ keys(state.sessions) || throw(ArgumentError("Choose an existing session."))
validatewebcommand(state, ::Val{:new}, argument) = !isempty(strip(argument)) && Symbol(argument) ∉ keys(state.sessions) || throw(ArgumentError("Choose a new session name."))

function validatewebcommand(state, ::Val{:fork}, argument)
    arguments = split(argument)
    length(arguments) ∈ (1, 2) || throw(ArgumentError("Enter a new session name and an optional history length."))
    validatewebcommand(state, Val(:new), String(first(arguments)))
    through = tryparse(Int, get(arguments, 2, "0"))
    through !== nothing && through >= 0 || throw(ArgumentError("History length must be a non-negative integer."))
end

function websubmit(host, text)
    lock(host.state) do value
        parsed = Base.invokelatest(value[].agent.plugins.commands, text)
        argument = webargument(Val(parsed.name), parsed.argument)
        validatewebcommand(value[], Val(parsed.name), argument)
        Base.invokelatest(dispatchcommand, host, Val(parsed.name), argument)
    end
end

webargument(::Val, argument) = argument
webargument(::Val{:new}, argument) = isempty(strip(argument)) ? string("session-", gensym(:web)) : argument

websubmit(host, selected::Symbol, text) = withsession(() -> websubmit(host, text), host, selected)

function serveweb(harness::Host; controller=ComponentController(harness), events=nothing, options...)
    stream = events === nothing ? subscribe(harness) : events
    targeted = (; submit=(session, text) -> websubmit(harness, session, text), snapshot=session -> webstate(controller, session))
    adapter = hoststate(harness).agent.plugins.web
    server = Base.invokelatest(adapter, text -> websubmit(harness, text); events=stream, snapshot=() -> webstate(controller), catalogue=() -> componentcatalog(controller), configure=(name, enabled) -> setcomponent!(controller, name, enabled), targeted, options...)
    Threads.@spawn begin
        wait(server)
        events === nothing && unsubscribe!(harness, stream)
    end
    server
end
