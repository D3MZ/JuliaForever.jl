module Fabric

import HTTP, JSON, SHA, TOML
using UUIDs: uuid4
using Random: RandomDevice

include("memory.jl")
include("lease.jl")
include("routing.jl")
include("discovery.jl")
include("service.jl")
include("progress.jl")
include("runtime.jl")

end

include("codec.jl")
include("journal.jl")

struct LocalCompute end

struct Mesh{N<:Fabric.Node}
    node::N
end

struct MeshExecutor{A}
    agent::A
end

struct MeshDriver{M}
    mesh::M
end

component(::Type{Mesh}, options) = Mesh(Fabric.Node(options.root, joinpath(options.directory, "mesh"), options.agent.settings.mesh, MeshExecutor(options.agent)))
componentdefault(::Type{Mesh}) = false
componenttitle(::Type{Mesh}) = "Compute and memory"
componentcategory(::Type{Mesh}) = "Core"

function settingsfields(settings::Fabric.Settings)
    fields = NamedTuple{fieldnames(typeof(settings))}(ntuple(index -> getfield(settings, index), fieldcount(typeof(settings))))
    merge(fields, (; cost=ismissing(settings.cost) ? "unknown" : settings.cost, weights=settingsfields(settings.weights)))
end

Fabric.Settings(settings::Fabric.Settings) = settings

componenttools(::Type{Mesh}) = (
    mesh=ToolSpec(:mesh, :mesh, "Inspect, route, or delegate compute through the peer mesh; read/write durable causal memory; discover authorized SSH machines and provision them. Concurrent memory/results remain explicit conflicts. replayable=true permits duplicate execution after partitions: use only for pure work or externally idempotent effects. Provisioning requires native Julia/project paths or an installer command.",
        (operation=(type="string", enum=("status", "route", "submit", "result", "retry", "cancel", "read", "write", "delete", "resolve", "repair", "discover", "probe", "bootstrap")),
         id=STRINGPROPERTY, key=STRINGPROPERTY, value=(description="JSON memory value",), parents=(type="array", items=STRINGPROPERTY),
         namespace=(type="string", enum=("memory", "session", "result")), version=STRINGPROPERTY,
         kind=(type="string", enum=("tool", "agent", "infer", "process")), payload=(type="object", additionalProperties=true),
         requirements=(type="object", additionalProperties=true), target=STRINGPROPERTY, replayable=BOOLEANPROPERTY,
         host=STRINGPROPERTY, system=(type="string", enum=("posix", "linux", "macos", "windows")), executable=STRINGPROPERTY, project=STRINGPROPERTY,
         restart_seconds=INTEGERPROPERTY, restart_attempts=INTEGERPROPERTY,
         config=STRINGPROPERTY, install=(type="array", items=STRINGPROPERTY), endpoint=STRINGPROPERTY, configuration=STRINGPROPERTY);
        required=(:operation,), operation=:dispatch),
)

computer(agent) = computer(get(agent.plugins, :mesh, LocalCompute()))
computer(compute::LocalCompute) = compute
computer(mesh::Mesh) = mesh
computer(::DisabledCapability) = LocalCompute()
meshassets(agent) = assetsource(get(agent.plugins, :assets, nothing))
modeltag(model) = "model:$(model.protocol):$(model.model):$(bytes2hex(sha256(model.endpoint)))"

meshagent(agent, root, directory) = assemble(agent, root, directory, Val(agent.settings.mesh.enabled))
assemble(agent, root, directory, ::Val{false}) = agent

function assemble(agent, root, directory, ::Val{true})
    settings = agent.settings.mesh
    push!(settings.tags, modeltag(agent.settings.model))
    append!(settings.tags, ("tool:" * string(name) for name in keys(agent.settings.tools)))
    append!(settings.tags, ("role:" * string(name) for name in keys(agent.plugins)))
    node = Fabric.Node(root, joinpath(directory, "mesh"), settings, MeshExecutor(agent))
    mesh = Mesh(node)
    journal = MeshJournal(agent.plugins.journal, node, meshassets(agent))
    for id in agent.plugins.journal(:list, nothing)
        key = "session/" * string(id)
        isempty(Fabric.heads(node.store, key)) && journal(:append, journalcheckpoint(agent.plugins.journal, id))
    end
    active = AgentSpec(merge(agent.plugins, (; mesh, journal)), merge(agent.settings, (; tools=merge(agent.settings.tools, componenttools(Mesh)))))
    Fabric.start!(node)
    atexit(() -> close(node))
    active
end

function meshrun(agent, node, session; emit=identity, ancestry=Dict())
    journal = MeshJournal(agent.plugins.journal, node, meshassets(agent))
    configured = AgentSpec(merge(agent.plugins, (; mesh=Mesh(node), journal)), merge(agent.settings, (; tools=merge(agent.settings.tools, componenttools(Mesh)))))
    account = meshaccount(journal, ancestry)
    Run(configured, session, nothing, Symbol(uuid4()), emit, emit, (Threads.Atomic{Bool}(true),),
        configured.plugins.skills(configured.settings.skills), childruns(session), account, ActionInbox())
end

meshnotice(node, id, notice::Notice) = notice
meshnotice(node, id, notice::Notice{StreamDelta}) = Fabric.publish!(node, id, string(notice.value.kind), notice.value.text)

function meshprofile(agent)
    skills = agent.plugins.skills(agent.settings.skills)
    Dict("model" => settingsfields(agent.settings.model), "system" => agent.settings.system,
        "options" => meshvalue(agent.settings.options), "limits" => meshvalue(agent.settings.limits),
        "tool_results" => meshvalue(agent.settings.tool_results), "read" => settingsfields(agent.settings.read),
        "shell" => settingsfields(agent.settings.shell), "prices" => meshvalue(agent.settings.prices),
        "responses" => settingsfields(agent.settings.responses), "pricing" => meshpricing(agent.settings.pricing),
        "tools" => toolcatalog(agent.settings.tools),
        "skills" => [Dict("name" => skill.name, "path" => skill.path, "content" => skill.content) for skill in skills])
end

function meshprofile(agent, profile)
    model = Model(symbolkeys(profile["model"]))
    modeltag(model) == modeltag(agent.settings.model) || throw(ArgumentError("This peer's inference profile does not match the delegated model."))
    available = merge(agent.settings.tools, componenttools(Mesh))
    tools = (; (Symbol(value["name"]) => ToolSpec(Symbol(value["name"]), String(value["description"]), symbolkeys(value["parameters"]),
        available[Symbol(value["name"])].plan, available[Symbol(value["name"])].owner) for value in profile["tools"])...)
    skills = Tuple(Skill(value["name"], value["path"], value["content"]) for value in profile["skills"])
    settings = merge(agent.settings, (; model, system=String(profile["system"]), tools, options=meshvalue(Val(:decode), profile["options"]),
        limits=meshvalue(Val(:decode), profile["limits"]), tool_results=meshvalue(Val(:decode), profile["tool_results"]),
        read=readsettings(symbolkeys(profile["read"])), shell=shellsettings(symbolkeys(profile["shell"])), prices=meshvalue(Val(:decode), profile["prices"]),
        responses=responsesettings(symbolkeys(profile["responses"])), pricing=meshpricing(agent.settings.pricing, profile["pricing"])))
    AgentSpec(merge(agent.plugins, (; skills=Returns(skills))), settings)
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
    session = meshsession(payload["session"]; assets=meshassets(agent))
    run = meshrun(agent, node, session)
    invocation = Invocation{Symbol(payload["role"])}(Symbol(payload["operation"]), meshvalue(Val(:decode), payload["arguments"]; assets=meshassets(agent)))
    result = performlocal(run, session, invocation, Symbol(payload["call_id"]))
    meshvalue(result; assets=meshassets(agent))
end

meshoptions(agent, ::Nothing) = agent
function meshoptions(agent, payload)
    values = meshvalue(Val(:decode), payload)
    AgentSpec(agent.plugins, merge(agent.settings, (; read=readsettings(values.read), shell=shellsettings(values.shell), tool_results=values.tool_results)))
end

function meshexecute(agent, node, ::Val{:infer}, payload)
    session = meshsession(payload["session"]; assets=meshassets(agent))
    model = Model(symbolkeys(payload["model"]))
    modeltag(model) == modeltag(agent.settings.model) || throw(ArgumentError("The selected peer does not provide this model."))
    tools = (; (Symbol(value["name"]) => ToolSpec(Symbol(value["name"]), String(value["description"]), symbolkeys(value["parameters"]), identity, nothing) for value in payload["tools"])...)
    settings = merge(agent.settings, (; model, system=String(payload["system"]), tools, options=meshvalue(Val(:decode), payload["options"]),
        tool_results=meshvalue(Val(:decode), payload["tool_results"]), prices=meshvalue(Val(:decode), payload["prices"]),
        responses=responsesettings(symbolkeys(payload["responses"])), pricing=meshpricing(agent.settings.pricing, payload["pricing"])))
    skills = Tuple(Skill(value["name"], value["path"], value["content"]) for value in payload["skills"])
    configured = AgentSpec(merge(agent.plugins, (; skills=Returns(skills))), settings)
    event = inferlocal(meshrun(configured, node, session; ancestry=payload, emit=notice -> meshnotice(node, payload["_work"], notice)), session)
    meshevent(event; assets=meshassets(agent))
end

function meshexecute(agent, node, ::Val{:agent}, payload)
    agent = meshprofile(agent, get(payload, "profile", nothing))
    session = meshsession(payload["session"]; assets=meshassets(agent))
    input = meshevent(payload["input"]; assets=meshassets(agent))
    run = meshrun(agent, node, session)
    account = meshaccount(run.agent.plugins.journal, payload)
    handle = spawnrun(run.agent, session, input; id=Symbol(payload["run"]), account=Ref(account), observe=notice -> meshnotice(node, payload["_work"], notice))
    timer = Timer(node.settings.interval_seconds; interval=node.settings.interval_seconds) do _
        cancelled = !isempty(Fabric.records(node, "cancel/" * payload["_work"]))
        cancelled && stop!(handle)
    end
    try
        meshsession(fetch(handle); assets=meshassets(agent))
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
    meshvalue(output; assets=meshassets(agent))
end

requirements(values) = Fabric.Requirements(; (Symbol(key) => value for (key, value) in pairs(values))...)
(mesh::Mesh{<:Fabric.Node})(request) = meshcall(mesh, Val(Symbol(request.arguments.operation)), request.arguments)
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
    result = Fabric.bootstrap(plan, delivered; script="using JuliaForever5; JuliaForever5.meshdaemon(only(ARGS))")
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

compute(::LocalCompute, run, session, invocation, id) = performlocal(run, session, invocation, id)

function compute(mesh::Mesh, run, session, invocation::Invocation{Role}, id) where Role
    route = string(Role) in mesh.node.settings.auto_tools && portabletool(Role, run.agent, mesh.node.execute.agent)
    compute(mesh, run, session, invocation, id, Val(route))
end

compute(mesh::Mesh, run, session, invocation, id, ::Val{false}) = performlocal(run, session, invocation, id)

function compute(mesh::Mesh, run, session, invocation::Invocation{Role}, id, ::Val{true}) where Role
    required = meshrequirements(mesh, run, Role)
    target = isempty(mesh.node.settings.workspace) ? mesh.node.id : "auto"
    payload = Dict("role" => string(Role), "operation" => string(invocation.operation), "arguments" => meshvalue(invocation.arguments; assets=meshassets(run.agent)),
        "session" => meshsession(session; assets=meshassets(run.agent)), "call_id" => string(id),
        "settings" => meshvalue((; read=settingsfields(run.agent.settings.read), shell=settingsfields(run.agent.settings.shell), tool_results=run.agent.settings.tool_results)))
    submitted = Fabric.submit!(mesh.node, :tool, payload; requirements=required, target, replayable=Role === :files && invocation.operation in (:read, :list, :search))
    meshresult(mesh, submitted, value -> meshvalue(Val(:decode), value; assets=meshassets(run.agent)); control=run.control)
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
    for _ in Iterators.takewhile(_ -> isempty(result["results"]) && result["status"] ∉ ("exhausted", "cancelled") && all(signal[] for signal in control) && Fabric.clock() < deadline, Iterators.repeated(mesh))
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

inference(::LocalCompute, run, session) = inferlocal(run, session)
function inference(mesh::Mesh, run, session)
    route = mesh.node.settings.auto_inference && modeltag(run.agent.settings.model) in mesh.node.settings.tags &&
        portableplugins(run.agent, mesh.node.execute.agent, (:provider, :context, :authentication))
    inference(mesh, run, session, Val(route))
end

inference(mesh::Mesh, run, session, ::Val{false}) = inferlocal(run, session)

function inference(mesh::Mesh, run, session, ::Val{true})
    model = run.agent.settings.model
    payload = Dict("session" => meshsession(session; assets=meshassets(run.agent)), "model" => settingsfields(model),
        "system" => run.agent.settings.system, "tools" => toolcatalog(run.agent.settings.tools),
        "options" => meshvalue(run.agent.settings.options), "skills" => [Dict("name" => skill.name, "path" => skill.path, "content" => skill.content) for skill in run.skills],
        "tool_results" => meshvalue(run.agent.settings.tool_results), "prices" => meshvalue(run.agent.settings.prices),
        "responses" => settingsfields(run.agent.settings.responses), "pricing" => meshpricing(run.agent.settings.pricing),
        "account" => string.(collect(run.account.path)), "prior" => meshvalue(run.account.prior))
    submitted = Fabric.submit!(mesh.node, :infer, payload; requirements=meshrequirements(mesh, run, :infer), replayable=false)
    response = meshresult(mesh, submitted, value -> meshevent(value; assets=meshassets(run.agent)); control=run.control, emit=delta -> publish(run, session, :delta, delta))
    inferresult(response)
end

inferresult(event::Event) = event
inferresult(value) = RunFailure("Mesh inference requires attention: " * JSON.json(value))
childdriver(::LocalCompute) = drive
childdriver(mesh::Mesh) = mesh.node.settings.auto_agents ? MeshDriver(mesh) : drive

function portable(mesh, agent)
    original = mesh.node.execute.agent
    modeltag(agent.settings.model) in mesh.node.settings.tags && portableplugins(agent, original, (:policy, :context, :provider, :authentication, :tools, :limits)) &&
        all(name -> name === :mesh || haskey(original.settings.tools, name) &&
        agent.settings.tools[name].plan === original.settings.tools[name].plan &&
        portabletool(agent.settings.tools[name], agent, original), keys(agent.settings.tools))
end

portableplugins(agent, original, roles) = all(role -> agent.plugins[role] === original.plugins[role], roles)
portabletool(tool, agent, original) = portabletool(tool.owner, agent, original)
portabletool(::Nothing, agent, original) = false
portabletool(owner::Symbol, agent, original) = haskey(original.plugins, owner) && agent.plugins[owner] === original.plugins[owner]

function (driver::MeshDriver)(agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock)
    meshdrive(driver, agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock, Val(portable(driver.mesh, agent)))
end

meshdrive(driver, agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock, ::Val{false}) =
    drive(agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock)

function meshdrive(driver, agent, source, input, id, emit, observe, control, children, checkpoint, account, inbox, clock, ::Val{true})
    mesh = driver.mesh
    session = initialsession(source, account, agent.settings.prices)
    isassigned(account) || (account[] = costaccount(agent.plugins.journal))
    clock.started[] = time_ns()
    payload = Dict("session" => meshsession(session; assets=meshassets(agent)), "input" => meshevent(input; assets=meshassets(agent)), "run" => string(id),
        "account" => string.(collect(account[].path)), "prior" => meshvalue(account[].prior), "profile" => meshprofile(agent))
    capabilities = [modeltag(agent.settings.model); ["tool:" * string(name) for name in keys(agent.settings.tools) if name !== :mesh]]
    required = Fabric.Requirements(; capabilities, workspace=mesh.node.settings.workspace, threads=0)
    target = isempty(mesh.node.settings.workspace) ? mesh.node.id : "auto"
    submitted = Fabric.submit!(mesh.node, :agent, payload; requirements=required, target, replayable=false)
    response = meshresult(mesh, submitted, value -> meshsession(value; assets=meshassets(agent)); control, emit=delta -> emit(Notice(session.id, id, :delta, delta)))
    completed = meshcompletion(response, session)
    events = Tuple(Iterators.drop(completed.history, length(session.history)))
    commit = Commit(id, session, events)
    meshcomplete!(agent.plugins.journal, response, commit, account[])
    checkpoint[] = completed
    emit(Notice(session.id, id, :commit, commit))
    emit(Notice(session.id, id, :usage, agent.plugins.usage((; history=completed.history, prices=agent.settings.prices))))
    emit(Notice(session.id, id, :finished, completed))
    completed
end

meshcompletion(session::Session, initial) = session
meshcompletion(value, initial) = appendhistory(initial, (RunFailure("Mesh agent requires attention: " * JSON.json(value)),))
function meshcomplete!(journal, session::Session, commit, account)
    record = meshadopt!(journal, session)
    costbook(journal, first(account.path))
    record
end
meshcomplete!(journal, response, commit, account) = savecheckpoint(journal, commit, account)

function meshdaemon(path)
    configuration = TOML.parsefile(path)
    if haskey(configuration, "mesh_join")
        credential = configuration["mesh_join"]["token"]
        target = configuration["mesh"]["token_file"]
        existing = Fabric.secret(target, () -> credential)
        existing == credential || throw(ArgumentError("The remote node belongs to a different mesh."))
    end
    agent = AgentSpec(path)
    mesh = agent.plugins.mesh
    println(Fabric.canonical(Fabric.status(mesh.node)))
    flush(stdout)
    wait(mesh.node.server[])
    0
end

appcommand(::Val{:mesh}, arguments::Tuple{AbstractString}) = meshdaemon(only(arguments))
