struct MeshExecutor{A}
    agent::A
    root::String
    directory::String
end

struct MeshDriver{M,T}
    mesh::M
    target::T
end

MeshDriver(mesh) = MeshDriver(mesh, nothing)

struct PeerMessage{M}
    target::String
    message::M
end

function enqueue!(host, state, chat, agent, work::PeerMessage)
    message = work.message
    initial = recordmessage!(host, state.sessions[chat], agent, message, (message.input,))
    driver = MeshDriver(computer(agent), work.target)
    submit(agent, initial; message.id, driver, observe=notice -> observehost(host, routed(notice, chat, message.id)))
end

meshpeers(::LocalCompute) = Pair{String,String}[]
function meshpeers(mesh::Mesh)
    Fabric.access(mesh.node) do state
        sort!([peer.id => peer.endpoint for peer in values(state.peers) if peer.reachable && Fabric.clock() - peer.observed <= mesh.node.settings.freshness_seconds])
    end
end

dispatchcommand(host, selected, ::Val{:mesh}, _) = connectpeers(computer(hoststate(host).agent))
connectpeers(::LocalCompute) = InvalidCommand("Enable Mesh and configure trusted seeds in [mesh] before connecting computers.")
function connectpeers(mesh::Mesh)
    Fabric.repair!(mesh.node)
    peers = meshpeers(mesh)
    isempty(peers) ? "No connected computers. Check the configured Mesh seeds." : join(("@$id · $endpoint" for (id, endpoint) in peers), '\n')
end

meshsettings(values) = Fabric.Settings(values)
function settingsfields(settings::Fabric.Settings)
    fields = NamedTuple{fieldnames(typeof(settings))}(ntuple(index -> getfield(settings, index), fieldcount(typeof(settings))))
    merge(fields, (; cost=ismissing(settings.cost) ? "unknown" : settings.cost, weights=settingsfields(settings.weights)))
end

Fabric.Settings(settings::Fabric.Settings) = settings

meshassets(agent::Agent) = meshassets(assetsource(get(agent.plugins, :assets, nothing)))
modeltag(model) = "model:$(model.protocol):$(model.model):$(bytes2hex(sha256(model.endpoint)))"

function assemble!(registry, agent, root, directory, ::Val{true})
    settings = agent.settings
    push!(settings.mesh.tags, modeltag(settings.model))
    append!(settings.mesh.tags, ("tool:" * string(name) for name in keys(settings.tools)))
    append!(settings.mesh.tags, ("role:" * string(name) for name in keys(agent.plugins)))
    executor = MeshExecutor(agent, root, joinpath(directory, "mesh"))
    plugins = merge(unregistered(registry, agent), (; journal=executor, mesh=Mesh))
    tools = merge(settings.tools, componenttools(Mesh))
    configure!(registry, plugins, merge(settings, (; tools)))
end

pluginentry(name, journal::MeshJournal, entries; disabled=false) = pluginentry(name, journal.node.execute, entries; disabled)

function pluginentry(name, executor::MeshExecutor, entries; disabled=false)
    function acquire(context)
        node = Fabric.Node(executor.root, executor.directory, executor.agent.settings.mesh, executor)
        release = current -> (close(node); current)
        (context, release, current -> (Cordis.provide(name, seed!(node))(current)..., nothing))
    end
    storage = Cordis.Component(; provisions=(name,), effects=acquire)
    Cordis.Entry(name, nothing, storage; disabled)
end

MeshJournal(agent::Agent, node) = MeshJournal(agent.journal, node, assetsource(get(agent.plugins, :assets, nothing)))

function seed!(node::Fabric.Node)
    agent = node.execute.agent
    journal = MeshJournal(agent, node)
    for id in agent.journal(:list, nothing)
        isempty(Fabric.heads(node.store, meshkey(id))) && journal(:append, journalcheckpoint(agent.journal, id))
    end
    journal
end

function pluginentry(name, ::Union{Type{Mesh},Mesh}, entries; disabled=false)
    function connect(context)
        mesh = component(Mesh, context)
        Fabric.start!(mesh.node)
        disconnect = current -> (Fabric.stop!(mesh.node); current)
        (context, disconnect, current -> (Cordis.provide(name, mesh)(current)..., nothing))
    end
    service = Cordis.Component(; dependencies=dependencies(Mesh), provisions=(name,), effects=connect)
    Cordis.Entry(name, nothing, service; disabled)
end

function meshagent(agent, node)
    plugins = merge(agent.plugins, (; mesh=Mesh(node), journal=MeshJournal(agent, node)))
    tools = merge(agent.settings.tools, componenttools(Mesh))
    Agent(plugins, merge(agent.settings, (; tools)); scheduler=agent.scheduler)
end

function meshrun(agent, node, session; emit=identity, ancestry=Dict())
    configured = meshagent(agent, node)
    account = meshaccount(configured.journal, ancestry)
    Run(configured, session, nothing, Symbol(uuid4()), emit, emit, (Threads.Atomic{Bool}(true),),
        skills(configured), childruns(session), account, ActionInbox(), Threads.Atomic{Bool}(false))
end

meshnotice(node, id, notice::Notice) = notice
meshnotice(node, id, notice::Notice{StreamDelta}) = Fabric.publish!(node, id, string(notice.value.kind), notice.value.text)

function meshprofile(agent)
    Dict("model" => settingsfields(agent.settings.model), "system" => agent.settings.system,
        "options" => meshvalue(agent.settings.options), "limits" => meshvalue(agent.settings.limits),
        "tool_results" => meshvalue(agent.settings.tool_results), "read" => settingsfields(agent.settings.read),
        "shell" => settingsfields(agent.settings.shell), "prices" => meshvalue(agent.settings.prices),
        "responses" => settingsfields(agent.settings.responses), "pricing" => meshpricing(agent.settings.pricing),
        "tools" => toolcatalog(agent.capabilities),
        "skills" => [Dict("name" => skill.name, "path" => skill.path, "content" => skill.content) for skill in skills(agent)])
end

function meshprofile(agent, profile)
    model = Model(symbolkeys(profile["model"]))
    modeltag(model) == modeltag(agent.settings.model) || throw(ArgumentError("This peer's inference profile does not match the delegated model."))
    available = merge(agent.settings.tools, componenttools(Mesh))
    tools = (; (Symbol(value["name"]) => meshcapability(available[Symbol(value["name"])], value) for value in profile["tools"])...)
    skills = Tuple(Skill(value["name"], value["path"], value["content"]) for value in profile["skills"])
    settings = merge(agent.settings, (; model, system=String(profile["system"]), tools, options=meshvalue(Val(:decode), profile["options"]),
        limits=meshvalue(Val(:decode), profile["limits"]), tool_results=meshvalue(Val(:decode), profile["tool_results"]),
        read=readsettings(symbolkeys(profile["read"])), shell=shellsettings(symbolkeys(profile["shell"])), prices=meshvalue(Val(:decode), profile["prices"]),
        responses=responsesettings(symbolkeys(profile["responses"])), pricing=meshpricing(agent.settings.pricing, profile["pricing"])))
    Agent(merge(agent.plugins, (; skills=Returns(skills))), settings; scheduler=agent.scheduler)
end

function meshcapability(tool, value)
    Fabric.canonical(schema(tool).parameters) == Fabric.canonical(value["parameters"]) || throw(ArgumentError("Incompatible schema for $(tool.name)."))
    Capability(tool, tool.callback; description=value["description"])
end

meshprofile(agent, ::Nothing) = agent
meshpricing(settings) = Base.structdiff(settingsfields(settings), NamedTuple{(:cache_path,)})
meshpricing(settings, values) = pricing(merge(settingsfields(settings), symbolkeys(values)))

function (executor::MeshExecutor)(node, work)
    payload = JSON.parse(work.payload)
    payload["_work"] = work.id
    meshexecute(executor.agent, node, Val(Symbol(work.kind)), payload)
end

function meshexecute(agent, node, ::Val{:tool}, payload)
    agent = meshoptions(agent, get(payload, "settings", nothing))
    session = meshsession(payload["session"]; assets=agent)
    run = meshrun(agent, node, session)
    role, operation = Symbol(payload["role"]), Symbol(payload["operation"])
    capability = only(tool for tool in values(run.agent.capabilities) if tool.owner === role && tool.operation === operation)
    invocation = parse(capability, meshvalue(Val(:decode), payload["arguments"]; assets=agent))
    result = performlocal(run, session, invocation, Symbol(payload["call_id"]))
    meshvalue(result; assets=agent)
end

meshoptions(agent, ::Nothing) = agent
function meshoptions(agent, payload)
    values = meshvalue(Val(:decode), payload)
    Agent(agent.plugins, merge(agent.settings, (; read=readsettings(values.read), shell=shellsettings(values.shell), tool_results=values.tool_results)); scheduler=agent.scheduler)
end

function meshexecute(agent, node, ::Val{:infer}, payload)
    session = meshsession(payload["session"]; assets=agent)
    model = Model(symbolkeys(payload["model"]))
    modeltag(model) == modeltag(agent.settings.model) || throw(ArgumentError("The selected peer does not provide this model."))
    tools = meshvalue(Val(:decode), payload["tools"])
    settings = merge(agent.settings, (; model, system=String(payload["system"]), options=meshvalue(Val(:decode), payload["options"]),
        tool_results=meshvalue(Val(:decode), payload["tool_results"]), prices=meshvalue(Val(:decode), payload["prices"]),
        responses=responsesettings(symbolkeys(payload["responses"])), pricing=meshpricing(agent.settings.pricing, payload["pricing"])))
    skills = Tuple(Skill(value["name"], value["path"], value["content"]) for value in payload["skills"])
    configured = Agent(merge(agent.plugins, (; skills=Returns(skills))), settings; scheduler=agent.scheduler)
    run = meshrun(configured, node, session; ancestry=payload, emit=notice -> meshnotice(node, payload["_work"], notice))
    event = inferlocal(run, session, tools)
    meshevent(event; assets=agent)
end

function meshexecute(agent, node, ::Val{:agent}, payload)
    agent = meshprofile(meshagent(agent, node), get(payload, "profile", nothing))
    session = meshsession(payload["session"]; assets=agent)
    input = isnothing(payload["input"]) ? nothing : meshevent(payload["input"]; assets=agent)
    account = meshaccount(agent.journal, payload)
    handle = submit(agent, session, input; id=Symbol(payload["run"]), account=Ref(account), observe=notice -> meshnotice(node, payload["_work"], notice))
    timer = Timer(node.settings.interval_seconds; interval=node.settings.interval_seconds) do _
        cancelled = !isempty(Fabric.records(node, "cancel/" * payload["_work"]))
        cancelled && stop!(handle)
    end
    try
        meshsession(fetch(handle); assets=agent)
    finally
        close(timer)
    end
end

function meshaccount(journal, payload)
    path = get(payload, "account", String[])
    isempty(path) ? costaccount(journal) : costaccount(journal, Tuple(UUID.(path)), meshvalue(Val(:decode), payload["prior"]))
end

function meshexecute(agent, node, ::Val{:process}, payload)
    command = Cmd(Cmd(String.(payload["argv"])); dir=node.root)
    command = addenv(command, "JULIAFOREVER_MESH_STORE" => node.store.directory, "JULIAFOREVER_MESH_PEER" => node.id, "JULIAFOREVER_MESH_WORK" => payload["_work"])
    output = capture(command, agent.settings.shell, get(payload, "timeout", agent.settings.shell.timeout_seconds))
    meshvalue(output; assets=agent)
end

requirements(values) = Fabric.Requirements(; (Symbol(key) => value for (key, value) in pairs(values))...)
function (mesh::Mesh)(request)
    operation = Val(request.arguments.operation)
    result = meshcall(mesh, operation, request.arguments.arguments)
    agent = request.run.agent
    object = write(agent.objects, result)
    text = JSON.json(receipt(operation, result, object))
    Output(object, preview(text, object, resultbudget(agent.settings)))
end

receipt(operation, result, object) = result
function receipt(::Val{:status}, result, object)
    peers = [(; id=p["id"], endpoint=p["endpoint"], reachable=p["reachable"], slots=p["slots"],
        os=p["capabilities"]["os"], architecture=p["capabilities"]["architecture"]) for p in result["snapshot"]["peers"]]
    (; id=result["id"], peers, active=result["active"], failures=result["failures"], ref=string(object))
end
receipt(::Val{:route}, result, object) = (; result.route, ref=string(object))
receipt(::Union{Val{:submit},Val{:retry}}, result, object) = (; status=result["status"], id=get(result, "id", nothing), peer=result["route"]["selected"],
    reason=result["route"]["reason"], durability=get(result, "durability", nothing), ref=string(object))
receipt(::Val{:result}, result, object) = (; id=result["id"], status=result["status"], attempts=result["attempts"], results=result["results"], ref=string(object))


meshcall(mesh, ::Val{:status}, arguments) = Fabric.status(mesh.node)
function meshcall(mesh, ::Val{:repair}, arguments)
    Fabric.access(_ -> Fabric.scrub!(mesh.node.store), mesh.node)
    Fabric.repair!(mesh.node)
    Fabric.status(mesh.node)
end
meshcall(mesh, ::Val{:result}, arguments) = Fabric.outcome(mesh.node, arguments.id)

function meshcall(mesh, ::Val{:retry}, arguments)
    previous = Fabric.outcome(mesh.node, arguments.id)
    work = Fabric.Work(only(previous["work"]))
    Fabric.submit!(mesh.node, work.kind, JSON.parse(work.payload); requirements=work.requirements,
        target=get(arguments, :target, work.target), replayable=work.replayable)
end

function meshcall(mesh, ::Val{:cancel}, arguments)
    id = Fabric.checkedhash(arguments.id)
    record = Fabric.access(_ -> Fabric.commit!(mesh.node.store, "cancel/" * id, Fabric.bytes((; requested_by=mesh.node.id)); author=mesh.node.id), mesh.node)
    Fabric.repair!(mesh.node)
    (; outcome=Fabric.outcome(mesh.node, id), durability=Fabric.receipt(mesh.node, record))
end

function meshcall(mesh, ::Val{:route}, arguments)
    view = Fabric.snapshot(mesh.node)
    decision = Fabric.route(view, requirements(get(arguments, :requirements, (;))); target=get(arguments, :target, "auto"), weights=mesh.node.settings.weights)
    (; snapshot=Fabric.wire(view), route=Fabric.wire(decision))
end

function meshpayload(mesh, ::Val{:agent}, payload)
    name = get(payload, :name, string(uuid4()))
    Dict("session" => meshsession(Session(Symbol(name))), "input" => meshevent(UserMessage(payload.prompt)), "run" => name)
end

function meshpayload(mesh, ::Val{:tool}, payload)
    Dict("role" => payload.role, "operation" => payload.operation, "arguments" => meshvalue(get(payload, :arguments, (;))),
        "session" => meshsession(Session(Symbol(uuid4()))), "call_id" => string(uuid4()))
end

meshpayload(mesh, ::Union{Val{:process},Val{:infer}}, payload) = payload

function meshcall(mesh, ::Val{:submit}, arguments)
    kind = Symbol(arguments.kind)
    payload = meshpayload(mesh, Val(kind), arguments.payload)
    requested = merge((; threads=kind === :agent ? 0 : 1), get(arguments, :requirements, (;)))
    Fabric.submit!(mesh.node, kind, payload; requirements=requirements(requested),
        target=get(arguments, :target, "auto"), replayable=get(arguments, :replayable, false))
end

function meshcall(mesh, ::Val{:read}, arguments)
    key = meshkey(arguments)
    values = Fabric.access(_ -> Fabric.readmemory(mesh.node.store, key), mesh.node)
    (; key=arguments.key, conflict=length(values) > 1, values=[(; version=value.version.id, deleted=value.version.deleted,
        value=JSON.parse(String(copy(value.bytes))), durability=Fabric.receipt(mesh.node, value.version)) for value in values])
end

meshcall(mesh, ::Val{:write}, arguments) = meshwrite(mesh, arguments, false)
meshcall(mesh, ::Val{:delete}, arguments) = meshwrite(mesh, merge(arguments, (; value=nothing)), true)

function meshcall(mesh, ::Val{:resolve}, arguments)
    haskey(arguments, :parents) || throw(ArgumentError("A resolution must name the observed conflicting parent versions."))
    meshresolve(mesh, Val(Symbol(get(arguments, :namespace, "memory"))), arguments)
end

meshresolve(mesh, ::Val{:memory}, arguments) = meshwrite(mesh, arguments, false)

function meshkey(arguments)
    namespace = get(arguments, :namespace, "memory")
    namespace in ("memory", "session", "result") || throw(ArgumentError("Unsupported memory namespace."))
    namespace * "/" * arguments.key
end

function meshresolve(mesh, ::Union{Val{:session},Val{:result}}, arguments)
    record = Fabric.access(mesh.node) do _
        key = meshkey(arguments)
        chosen = Fabric.version(mesh.node.store, arguments.version)
        chosen.key == key && chosen.id in arguments.parents || throw(ArgumentError("Choose a version among the observed parents of this key."))
        Fabric.commit!(mesh.node.store, key, read(mesh.node.store, chosen.value); parents=arguments.parents, author=mesh.node.id)
    end
    Fabric.repair!(mesh.node)
    Fabric.receipt(mesh.node, record)
end

function meshwrite(mesh, arguments, deleted)
    record = Fabric.access(mesh.node) do _
        key = "memory/" * arguments.key
        current = Fabric.heads(mesh.node.store, key)
        length(current) <= 1 || haskey(arguments, :parents) || throw(ArgumentError("Memory has concurrent values; resolve the observed parent versions explicitly."))
        parents = get(arguments, :parents, [value.id for value in current])
        Fabric.commit!(mesh.node.store, key, Fabric.bytes(arguments.value); parents, author=mesh.node.id, deleted)
    end
    Fabric.repair!(mesh.node)
    Fabric.receipt(mesh.node, record)
end

function meshcall(mesh, ::Val{:discover}, arguments)
    settings = mesh.node.settings
    (; ssh_hosts=Fabric.discover(expanduser(settings.ssh_config); hosts=settings.ssh_hosts), mesh=Fabric.status(mesh.node))
end

function meshplan(mesh, arguments)
    Fabric.SSH(; host=arguments.host, system=arguments.system, executable=arguments.executable, project=arguments.project, config=arguments.config,
        install=get(arguments, :install, ()), timeout=ceil(Int, mesh.node.settings.timeout_seconds),
        restart_seconds=get(arguments, :restart_seconds, ceil(Int, mesh.node.settings.restart_seconds)), restart_attempts=get(arguments, :restart_attempts, mesh.node.settings.restart_attempts))
end

function meshcall(mesh, ::Val{:probe}, arguments)
    script = "using TOML; TOML.print(Dict(\"os\"=>lowercase(string(Sys.KERNEL)), \"architecture\"=>string(Sys.ARCH), \"threads\"=>Sys.CPU_THREADS, \"memory\"=>Sys.total_memory(), \"free_memory\"=>Sys.free_memory(), \"julia\"=>string(VERSION)))"
    Fabric.wire(Fabric.probe(meshplan(mesh, arguments); script))
end

function meshcall(mesh, ::Val{:bootstrap}, arguments)
    configuration = TOML.parse(arguments.configuration)
    configuration["mesh"]["enabled"] == true || throw(ArgumentError("Remote mesh must be enabled."))
    address = Fabric.endpoint(arguments.endpoint, mesh.node.settings)
    plan = meshplan(mesh, arguments)
    configuration["mesh"]["token_file"] = plan.config * ".token"
    configuration["mesh_join"] = Dict("token" => mesh.node.token)
    delivered = sprint(io -> TOML.print(io, configuration; sorted=true))
    result = Fabric.bootstrap(plan, delivered; script="using JuliaForever; JuliaForever.meshdaemon(only(ARGS))")
    if result.success
        Fabric.access(state -> Fabric.learn!(mesh.node, state, (address,)), mesh.node)
        Fabric.repair!(mesh.node)
    end
    (; provisioning=Fabric.wire(result), mesh=Fabric.status(mesh.node), endpoint=address)
end

function meshrequirements(mesh, run, role)
    shared = mesh.node.settings.workspace
    capabilities = role === :infer ? [modeltag(run.agent.settings.model)] : ["role:" * string(role)]
    Fabric.Requirements(; capabilities, workspace=shared, os=role === :shell ? Fabric.systemname(Val(Sys.KERNEL)) : "")
end

function compute(mesh::Mesh, run, session, invocation::Invocation{Role}, id) where Role
    route = string(Role) in mesh.node.settings.auto_tools && portabletool(Role, run.agent, mesh.node.execute.agent)
    compute(mesh, run, session, invocation, id, Val(route))
end

compute(mesh::Mesh, run, session, invocation, id, ::Val{false}) = performlocal(run, session, invocation, id)

function compute(mesh::Mesh, run, session, invocation::Invocation{Role}, id, ::Val{true}) where Role
    required = meshrequirements(mesh, run, Role)
    target = isempty(mesh.node.settings.workspace) ? mesh.node.id : "auto"
    payload = Dict("role" => string(Role), "operation" => string(invocation.operation), "arguments" => meshvalue(invocation.arguments; assets=run.agent),
        "session" => meshsession(session; assets=run.agent), "call_id" => string(id),
        "settings" => meshvalue((; read=settingsfields(run.agent.settings.read), shell=settingsfields(run.agent.settings.shell), tool_results=run.agent.settings.tool_results)))
    submitted = Fabric.submit!(mesh.node, :tool, payload; requirements=required, target, replayable=Role === :files && invocation.operation in (:read, :list, :search))
    meshresult(mesh, submitted, value -> meshvalue(Val(:decode), value; assets=run.agent); control=run.control)
end

function meshresult(mesh, submitted, decode; control=(), emit=identity)
    if haskey(submitted, "id")
        result = meshwait(mesh, submitted["id"], control, emit)
        length(result["results"]) == 1 ? decode(only(result["results"])["value"]["value"]) : (; mesh=result)
    else
        (; mesh=submitted)
    end
end

function meshwait(mesh, id, control, emit)
    deadline = Fabric.clock() + mesh.node.settings.wait_seconds
    result = Fabric.outcome(mesh.node, id)
    cursor = Fabric.Cursor()
    for _ in Iterators.takewhile(_ -> Fabric.ispending(result) && all(signal[] for signal in control) && Fabric.clock() < deadline, Iterators.repeated(mesh))
        cursor = meshprogress(mesh, id, cursor, emit)
        sleep(mesh.node.settings.interval_seconds)
        result = Fabric.outcome(mesh.node, id)
    end
    meshprogress(mesh, id, cursor, emit)
    all(signal[] for signal in control) || meshcall(mesh, Val(:cancel), (; id))
    result
end

function meshprogress(mesh, id, cursor, emit)
    progress = Fabric.progress!(mesh.node, id, cursor)
    foreach(event -> emit(StreamDelta(Symbol(event.kind), event.text)), progress.events)
    progress.cursor
end

function inference(mesh::Mesh, run, session)
    route = mesh.node.settings.auto_inference && modeltag(run.agent.settings.model) in mesh.node.settings.tags &&
        portableplugins(run.agent, mesh.node.execute.agent, (:provider, :context, :authentication))
    inference(mesh, run, session, Val(route))
end

inference(mesh::Mesh, run, session, ::Val{false}) = inferlocal(run, session)

function inference(mesh::Mesh, run, session, ::Val{true})
    model = run.agent.settings.model
    payload = Dict("session" => meshsession(session; assets=run.agent), "model" => settingsfields(model),
        "system" => run.agent.settings.system, "tools" => meshvalue(toolcatalog(run.agent.capabilities)),
        "options" => meshvalue(run.agent.settings.options), "skills" => [Dict("name" => skill.name, "path" => skill.path, "content" => skill.content) for skill in run.skills],
        "tool_results" => meshvalue(run.agent.settings.tool_results), "prices" => meshvalue(run.agent.settings.prices),
        "responses" => settingsfields(run.agent.settings.responses), "pricing" => meshpricing(run.agent.settings.pricing),
        "account" => string.(collect(run.account.path)), "prior" => meshvalue(run.account.prior))
    submitted = Fabric.submit!(mesh.node, :infer, payload; requirements=meshrequirements(mesh, run, :infer), replayable=false)
    response = meshresult(mesh, submitted, value -> meshevent(value; assets=run.agent); control=run.control, emit=delta -> publish(run, session, :delta, delta))
    inferresult(response)
end

inferresult(event::Event) = event
inferresult(value) = RunFailure("Mesh inference requires attention: " * JSON.json(value))
childdriver(mesh::Mesh, agent) = mesh.node.settings.auto_agents && portable(mesh, agent) ? MeshDriver(mesh) : drive

function portable(mesh, agent)
    original = mesh.node.execute.agent
    modeltag(agent.settings.model) in mesh.node.settings.tags && portableplugins(agent, original, (:policy, :context, :provider, :authentication, :limits)) &&
        all(name -> name === :mesh || haskey(original.settings.tools, name) &&
        agent.settings.tools[name] === original.settings.tools[name] &&
        portabletool(agent.settings.tools[name], agent, original), keys(agent.settings.tools))
end

portableplugins(agent, original, roles) = all(role -> agent.plugins[role] === original.plugins[role], roles)
portabletool(tool, agent, original) = portabletool(tool.owner, agent, original)
portabletool(::Nothing, agent, original) = false
portabletool(owner::Symbol, agent, original) = haskey(original.plugins, owner) && agent.plugins[owner] === original.plugins[owner]

# Addressed notebooks use the peer's own agent. Only automatic delegation
# transfers a portable local profile and requires a matching workspace.
delegateagent(mesh, agent, payload, target::String) = Fabric.submit!(mesh.node, :agent, payload; requirements=Fabric.Requirements(; threads=0), target, replayable=false)
function delegateagent(mesh, agent, payload, ::Nothing)
    capabilities = [modeltag(agent.settings.model); ["tool:" * string(name) for name in keys(agent.settings.tools) if name !== :mesh]]
    required = Fabric.Requirements(; capabilities, workspace=mesh.node.settings.workspace, threads=0)
    target = isempty(mesh.node.settings.workspace) ? mesh.node.id : "auto"
    Fabric.submit!(mesh.node, :agent, merge(payload, Dict("profile" => meshprofile(agent))); requirements=required, target, replayable=false)
end

function (driver::MeshDriver)(agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock, handoff)
    mesh = driver.mesh
    session = initialsession(source, account, agent.settings.prices)
    isassigned(account) || (account[] = costaccount(agent.plugins.journal))
    clock.started[] = time_ns()
    payload = Dict("session" => meshsession(session; assets=agent), "input" => (isnothing(input) ? nothing : meshevent(input; assets=agent)), "run" => string(id),
        "account" => string.(collect(account[].path)), "prior" => meshvalue(account[].prior))
    submitted = delegateagent(mesh, agent, payload, driver.target)
    response = meshresult(mesh, submitted, value -> meshsession(value; assets=agent); control, emit=delta -> emit(Notice(session.id, id, :delta, delta)))
    completed = meshcompletion(response, session)
    events = Tuple(Iterators.drop(completed.history, length(session.history)))
    commit = Commit(id, session, events)
    meshcomplete!(agent.journal, response, account[])
    checkpoint[] = completed
    emit(Notice(session.id, id, :commit, commit))
    emit(Notice(session.id, id, :usage, usage(agent, completed.history)))
    emit(Notice(session.id, id, :finished, completed))
    completed
end

meshcompletion(session::Session, initial) = session
meshcompletion(value, initial) = appendhistory(initial, (RunFailure("Mesh agent requires attention: " * JSON.json(value)),))
function meshcomplete!(journal, session::Session, account)
    record = meshadopt!(journal, session)
    costbook(journal, first(account.path))
    record
end
# A timed-out worker may still commit. Only its own checkpoints belong in that session.
meshcomplete!(journal, response, account) = nothing

function meshdaemon(path)
    configuration = TOML.parsefile(path)
    if haskey(configuration, "mesh_join")
        credential = configuration["mesh_join"]["token"]
        target = configuration["mesh"]["token_file"]
        existing = Fabric.secret(target, () -> credential)
        existing == credential || throw(ArgumentError("The remote node belongs to a different mesh."))
    end
    get(get(configuration, "mesh", Dict()), "enabled", false) === true || throw(ArgumentError("Set mesh.enabled = true in the peer configuration."))
    agent = Agent(path)
    mesh = agent.plugins.mesh
    atexit(() -> Cordis.reconcile!(agent.settings.pluginregistry.loader, ()))
    println(Fabric.canonical(Fabric.status(mesh.node)))
    flush(stdout)
    wait(mesh.node.server[])
    0
end
