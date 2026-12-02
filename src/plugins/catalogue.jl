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
    image_generation=(name="Image generation", description="Generate a PNG using the Codex sign-in.", category="Tools", tools=(:generate_image,)),
    dictation=(name="Dictation", description="Transcribe terminal microphone recordings through Codex.", category="Interfaces"),
    live_voice=(name="Live voice", description="Start a separate OpenAI Realtime voice session from the terminal.", category="Interfaces"),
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
    (; components=sort(collect(entries); by=entry -> (entry.category, entry.name)), snapshot.generation)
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

function webstate(controller::ComponentController)
    synccomponents!(controller)
    state = hoststate(controller.host)
    sessions = map(sort(collect(values(state.sessions)); by=session -> string(session.id))) do session
        pending = Tuple(string(handle.id) for handle in get(state.pending, session.id, ()) if !istaskdone(handle.task))
        id, events = jsonview(session)
        (; id, title=webtitle(events, id), events, status=sessionstatus(state, session), run=sessionrun(sessionhandle(state, session.id)), pending, usage=state.agent.plugins.usage((; history=session.history, prices=state.agent.settings.prices)))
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
        state = currenthost!(host, value)
        parsed = Base.invokelatest(state.agent.plugins.commands, text)
        argument = webargument(Val(parsed.name), parsed.argument)
        validatewebcommand(state, Val(parsed.name), argument)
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
