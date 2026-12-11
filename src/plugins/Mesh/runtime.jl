struct Settings{T,W}
    enabled::Bool
    bind::String
    port::Int
    advertise::String
    seeds::Vector{String}
    token_file::String
    replicas::Int
    interval_seconds::T
    timeout_seconds::T
    freshness_seconds::T
    wait_seconds::T
    max_body_bytes::Int
    max_attempts::Int
    retry_seconds::T
    restart_seconds::T
    restart_attempts::Int
    allow_plaintext::Bool
    runtimes::Vector{String}
    tags::Vector{String}
    workspace::String
    cost::Union{Missing,T}
    auto_tools::Vector{String}
    auto_agents::Bool
    auto_inference::Bool
    ssh_config::String
    ssh_hosts::Vector{String}
    weights::W
end

function Settings(values)
    intervals = float.((values.interval_seconds, values.timeout_seconds, values.freshness_seconds, values.wait_seconds, values.retry_seconds, values.restart_seconds))
    all(value -> isfinite(value) && value > zero(value), intervals) || throw(ArgumentError("Mesh intervals must be positive and finite."))
    min(values.replicas, values.max_body_bytes, values.max_attempts, values.restart_attempts) > 0 || throw(ArgumentError("Mesh redundancy and limits must be positive."))
    0 <= values.port <= 65535 || throw(ArgumentError("Invalid mesh port."))
    all(role -> role in ("files", "shell"), values.auto_tools) || throw(ArgumentError("Automatic tool routing supports files and shell; stateful roles retain their native owner."))
    values.allow_plaintext || values.bind in ("127.0.0.1", "::1", "localhost") || throw(ArgumentError("Bind to loopback behind TLS, or explicitly enable plaintext for an encrypted private overlay."))
    weights = Weights(; values.weights...)
    price = values.cost == "unknown" ? missing : float(values.cost)
    ismissing(price) || isfinite(price) && price >= zero(price) || throw(ArgumentError("Mesh cost must be nonnegative or unknown."))
    Settings(values.enabled, String(values.bind), values.port, String(values.advertise), String[values.seeds...], String(values.token_file),
        values.replicas, intervals[1], intervals[2], intervals[3], intervals[4], values.max_body_bytes, values.max_attempts, intervals[5], intervals[6], values.restart_attempts,
        values.allow_plaintext, String[values.runtimes...], String[values.tags...], String(values.workspace), price,
        String[values.auto_tools...], values.auto_agents, values.auto_inference, String(values.ssh_config), String[values.ssh_hosts...], weights)
end

struct Work{R,T}
    id::String
    owner::String
    target::String
    kind::String
    payload::String
    requirements::R
    replayable::Bool
    created::T
    nonce::String
end

function wire(work::Work)
    Dict("schema" => 1, "owner" => work.owner, "target" => work.target, "kind" => work.kind, "payload" => JSON.parse(work.payload),
        "requirements" => wire(work.requirements), "replayable" => work.replayable, "created" => work.created, "nonce" => work.nonce)
end

function Work(value::AbstractDict)
    Set(keys(value)) == Set(("schema", "owner", "target", "kind", "payload", "requirements", "replayable", "created", "nonce")) || throw(ArgumentError("Invalid work fields."))
    value["schema"] isa Integer && !(value["schema"] isa Bool) && value["schema"] == 1 || throw(ArgumentError("Unsupported work schema."))
    value["replayable"] isa Bool || throw(ArgumentError("A work replay policy must be Boolean."))
    all(key -> value[key] isa AbstractString && !isempty(value[key]), ("owner", "target", "kind", "nonce")) || throw(ArgumentError("A work request needs an owner, target, kind, and nonce."))
    data = canonical(value)
    Work(digest(data), String(value["owner"]), String(value["target"]), String(value["kind"]), canonical(value["payload"]),
        Requirements(value["requirements"]), Bool(value["replayable"]), float(value["created"]), String(value["nonce"]))
end

mutable struct State{T}
    peers::Dict{String,Peer{T}}
    endpoints::Set{String}
    inventories::Dict{String,Set{String}}
    active::Dict{String,Requirements{T}}
    tasks::Dict{String,Task}
    progress::Dict{String,Progress}
    failures::Dict{String,String}
    endpoint::String
end

struct Node{E,S,T,L}
    id::String
    root::String
    store::Store
    settings::S
    token::String
    execute::E
    state::Channel{State{T}}
    running::Threads.Atomic{Bool}
    server::Base.RefValue{HTTP.Server}
    maintenance::Base.RefValue{Task}
    lease::L
end

clock() = time_ns() / 1_000_000_000
bytes(value) = collect(codeunits(canonical(value)))

function access(operation, node::Node)
    state = take!(node.state)
    try
        operation(state)
    finally
        put!(node.state, state)
    end
end

function secret(path, create)
    isfile(path) || persist(path, collect(codeunits(create())))
    String(strip(read(path, String)))
end

function endpoint(address, settings)
    uri = HTTP.URI(address)
    uri.scheme in ("https", "http") && !isempty(uri.host) && isempty(uri.userinfo) && isempty(uri.query) && isempty(uri.fragment) && uri.path in ("", "/") ||
        throw(ArgumentError("Mesh endpoints must be HTTP(S) origins without credentials."))
    uri.scheme == "https" || settings.allow_plaintext || uri.host in ("127.0.0.1", "localhost", "::1") ||
        throw(ArgumentError("Remote mesh HTTP requires an explicitly trusted encrypted overlay; use HTTPS otherwise."))
    String(rstrip(String(address), '/'))
end

function Node(root, directory, settings::Settings, execute)
    store = Store(directory)
    lease = Lease(joinpath(store.directory, "daemon.lock"))
    try
        id = secret(joinpath(store.directory, "identity"), () -> string(uuid4()))
        tokenpath = isempty(settings.token_file) ? joinpath(store.directory, "token") : abspath(expanduser(settings.token_file))
        token = secret(tokenpath, () -> bytes2hex(rand(RandomDevice(), UInt8, 32)))
        ncodeunits(token) >= 32 || throw(ArgumentError("Mesh credentials must contain at least 32 bytes."))
        knownpath = joinpath(store.directory, "peers.json")
        known = isfile(knownpath) ? String[JSON.parse(read(knownpath, String))...] : String[]
        addresses = Set(endpoint(value, settings) for value in union(settings.seeds, known))
        measure = zero(clock())
        state = State(Dict{String,Peer{typeof(measure)}}(), addresses, Dict{String,Set{String}}(), Dict{String,Requirements{typeof(measure)}}(), Dict{String,Task}(), Dict{String,Progress}(), Dict{String,String}(), "")
        channel = Channel{typeof(state)}(1)
        put!(channel, state)
        Node(id, abspath(root), store, settings, token, execute, channel, Threads.Atomic{Bool}(false), Ref{HTTP.Server}(), Ref{Task}(), lease)
    catch
        close(lease)
        rethrow()
    end
end

struct Inventory
    blocks::Vector{String}
    versions::Vector{String}
end

dependencies(store, record::Version) = dependencies(store, record, Val(startswith(record.key, "result/")))
dependencies(store, record, ::Val{false}) = String[]

function dependencies(store, record, ::Val{true})
    payload = JSON.parse(String(read(store, record.value)))
    ids = get(payload, "dependencies", String[])
    ids isa AbstractVector || throw(ArgumentError("Result dependencies must be an array of version addresses."))
    String[checkedhash(id) for id in ids]
end

function inventory(node, state)
    healthy = String[]
    for id in blocks(node.store)
        try
            read(node.store, id)
            push!(healthy, id)
            delete!(state.failures, "block/" * id)
        catch error
            state.failures["block/" * id] = sprint(showerror, error)
        end
    end
    available = Set(healthy)
    records = [version(node.store, id) for id in versions(node.store) if id in available]
    required = Dict{String,Vector{String}}()
    for record in records
        record.value in available || continue
        try
            required[record.id] = dependencies(node.store, record)
            delete!(state.failures, "version/" * record.id)
        catch error
            state.failures["version/" * record.id] = sprint(showerror, error)
        end
    end
    complete = Set{String}()
    ready = filter(record -> haskey(required, record.id) && all(in(complete), record.parents) && all(in(complete), required[record.id]), records)
    for _ in Iterators.takewhile(_ -> !isempty(ready), Iterators.repeated(node))
        union!(complete, (record.id for record in ready))
        ready = filter(record -> record.id ∉ complete && haskey(required, record.id) && all(in(complete), record.parents) && all(in(complete), required[record.id]), records)
    end
    Inventory(healthy, sort!(collect(complete)))
end

function localpeer(node, state, content=inventory(node, state))
    capabilities = assess(node.root; runtimes=node.settings.runtimes, tags=node.settings.tags, workspace=node.settings.workspace)
    threads = sum(value.threads for value in values(state.active); init=0)
    memory = sum(value.memory for value in values(state.active); init=Int64(0))
    Peer(node.id, state.endpoint, capabilities, max(0, capabilities.threads - threads), max(Int64(0), capabilities.free_memory - memory),
        zero(clock()), node.settings.cost, clock(), true, content.blocks)
end

function snapshot(node::Node, state, content=inventory(node, state))
    peers = [value for value in values(state.peers) if value.id != node.id]
    push!(peers, localpeer(node, state, content))
    Snapshot(sort!(peers; by=value -> value.id), clock(), node.settings.freshness_seconds)
end

snapshot(node::Node) = access(state -> snapshot(node, state), node)

function manifest(node::Node)
    access(node) do state
        content = inventory(node, state)
        Dict("schema" => 1, "peer" => wire(localpeer(node, state, content)), "endpoints" => sort!(collect(state.endpoints)),
            "versions" => content.versions, "blocks" => content.blocks)
    end
end

function remember!(node, value, elapsed)
    value["schema"] == 1 || throw(ArgumentError("Incompatible mesh protocol."))
    remote = value["peer"]
    address = endpoint(String(remote["endpoint"]), node.settings)
    peer = Peer(String(remote["id"]), address, Capabilities(remote["capabilities"]), Int(remote["slots"]), Int64(remote["free_memory"]),
        float(elapsed), restorecost(remote["cost"]), clock(), true, String[remote["blocks"]...])
    peer.id == node.id && throw(ArgumentError("Peer identity is duplicated; each machine needs its own state directory."))
    access(node) do state
        state.peers[peer.id] = peer
        state.inventories[peer.id] = Set(String[value["versions"]...])
        union!(state.endpoints, (endpoint(String(item), node.settings) for item in value["endpoints"]))
        push!(state.endpoints, address)
        delete!(state.endpoints, state.endpoint)
        delete!(state.failures, address)
        persist(joinpath(node.store.directory, "peers.json"), bytes(sort!(collect(state.endpoints))))
        peer
    end
end

struct LimitedBuffer <: IO
    io::IOBuffer
    limit::Int
end

function Base.unsafe_write(buffer::LimitedBuffer, pointer::Ptr{UInt8}, count::UInt)
    count <= buffer.limit - position(buffer.io) || throw(ArgumentError("Mesh response exceeds the configured byte limit."))
    unsafe_write(buffer.io, pointer, count)
end

function Base.write(buffer::LimitedBuffer, value::UInt8)
    position(buffer.io) < buffer.limit || throw(ArgumentError("Mesh response exceeds the configured byte limit."))
    write(buffer.io, value)
end

function request(node, address, method, path, body=UInt8[])
    length(body) <= node.settings.max_body_bytes || throw(ArgumentError("Mesh request exceeds the configured byte limit."))
    output = LimitedBuffer(IOBuffer(), node.settings.max_body_bytes)
    response = HTTP.request(method, endpoint(address, node.settings) * path,
        ["Authorization" => "Bearer " * node.token, "Content-Type" => "application/json"], body;
        connect_timeout=node.settings.timeout_seconds, request_timeout=node.settings.timeout_seconds,
        response_stream=output, max_decompressed_size=node.settings.max_body_bytes,
        retry=false, redirect=false, cookies=false, status_exception=false)
    payload = take!(output.io)
    200 <= response.status < 300 || throw(ErrorException("Mesh peer returned HTTP $(response.status): $(String(payload))"))
    payload
end

function exchange!(node::Node, address)
    started = clock()
    remote = JSON.parse(String(request(node, address, "POST", "/exchange", bytes(manifest(node)))))
    remember!(node, remote, clock() - started)
    own = access(state -> inventory(node, state).blocks, node)
    theirs = String[remote["blocks"]...]
    for id in setdiff(theirs, own)
        payload = request(node, address, "GET", "/blocks/" * checkedhash(id))
        access(_ -> put!(node.store, id, payload), node)
    end
    access(_ -> merge!(node.store, String[remote["versions"]...]), node)
    for id in setdiff(own, theirs)
        payload = access(_ -> read(node.store, id), node)
        request(node, address, "PUT", "/blocks/" * id, payload)
    end
    registered = access(state -> inventory(node, state).versions, node)
    confirmed = JSON.parse(String(request(node, address, "POST", "/versions", bytes(registered))))
    access(state -> state.inventories[String(remote["peer"]["id"])] = Set(String[confirmed["versions"]...]), node)
    remote
end

function failure!(node, address, error)
    access(node) do state
        state.failures[address] = sprint(showerror, error)
        for (id, peer) in state.peers
            if peer.endpoint == address
                state.peers[id] = Peer(peer.id, peer.endpoint, peer.capabilities, peer.slots, peer.free_memory, peer.latency, peer.cost, peer.observed, false, peer.blocks)
            end
        end
        state.failures[address]
    end
end

function repair!(node::Node)
    addresses = access(state -> sort!(collect(state.endpoints)), node)
    @sync for address in addresses
        Threads.@spawn try
            exchange!(node, address)
        catch error
            failure!(node, address, error)
        end
    end
    status(node)
end

function receipt(node, record::Version)
    access(node) do state
        islocal = record.id in inventory(node, state).versions
        confirmed = [fill(node.id, Int(islocal)); sort!([id for (id, inventory) in state.inventories if record.id in inventory &&
            haskey(state.peers, id) && state.peers[id].reachable && clock() - state.peers[id].observed <= node.settings.freshness_seconds])]
        Dict("version" => record.id, "locally_durable" => islocal, "confirmed_peers" => confirmed, "replicas" => length(confirmed),
            "desired_replicas" => node.settings.replicas, "repair_deficit" => max(0, node.settings.replicas - length(confirmed)))
    end
end

function status(node::Node)
    view = snapshot(node)
    access(node) do state
        Dict("id" => node.id, "endpoint" => state.endpoint, "snapshot" => wire(view), "active" => sort!(collect(keys(state.active))),
            "failures" => copy(state.failures), "versions" => length(versions(node.store)), "blocks" => length(blocks(node.store)),
            "desired_replicas" => node.settings.replicas)
    end
end

function submit!(node::Node, kind, payload; requirements=Requirements(), target="auto", replayable=false)
    view = snapshot(node)
    decision = route(view, requirements; target, weights=node.settings.weights)
    if isempty(decision.selected)
        Dict("status" => "unavailable", "route" => wire(decision), "snapshot" => wire(view))
    else
        work = Work(Dict("schema" => 1, "owner" => decision.selected, "target" => String(target), "kind" => String(kind), "payload" => payload,
            "requirements" => wire(requirements), "replayable" => replayable, "created" => time(), "nonce" => string(uuid4())))
        record = access(_ -> commit!(node.store, "task/" * work.id, bytes(wire(work)); parents=String[], author=node.id), node)
        repair!(node)
        step!(node)
        Dict("id" => work.id, "status" => "submitted", "route" => wire(decision), "snapshot" => wire(view), "durability" => receipt(node, record))
    end
end

function records(node, state, prefix, content=inventory(node, state))
    entries = [version(node.store, id) for id in content.versions]
    selected = filter(record -> startswith(record.key, prefix), entries)
    superseded = Set(parent for record in selected for parent in record.parents)
    [MemoryValue(record, read(node.store, record.value)) for record in selected if record.id ∉ superseded]
end

records(node, prefix) = access(state -> records(node, state, prefix), node)

function resultrecords(node, id, content)
    available = Set(content.blocks)
    entries = [version(node.store, versionid) for versionid in versions(node.store) if versionid in available]
    selected = filter(record -> record.key == "result/" * id && record.value in available, entries)
    superseded = Set(parent for record in selected for parent in record.parents)
    [MemoryValue(record, read(node.store, record.value)) for record in selected if record.id ∉ superseded]
end

function outcome(node::Node, id)
    checkedhash(id)
    access(node) do state
        content = inventory(node, state)
        tasks = records(node, state, "task/" * id, content)
        results = resultrecords(node, id, content)
        attempts = records(node, state, "attempt/" * id * "/", content)
        cancellations = records(node, state, "cancel/" * id, content)
        requests = [JSON.parse(String(value.bytes)) for value in tasks]
        data = [Dict("version" => value.version.id, "value" => JSON.parse(String(value.bytes))) for value in results if value.version.id in content.versions]
        pending = [Dict("version" => value.version.id, "missing_dependencies" => setdiff(dependencies(node.store, value.version), content.versions))
            for value in results if value.version.id ∉ content.versions]
        logs = [JSON.parse(String(value.bytes)) for value in attempts]
        status = if !isempty(pending)
            "replicating"
        elseif !isempty(data)
            length(data) == 1 ? "complete" : "conflict"
        elseif haskey(state.active, id)
            "running"
        elseif !isempty(cancellations) && isempty(logs)
            "cancelled"
        elseif isempty(tasks)
            "unknown"
        elseif isempty(logs)
            "pending"
        elseif !Work(only(requests)).replayable
            "indeterminate"
        elseif !isempty(cancellations) && all(value -> value["status"] != "running", logs)
            "cancelled"
        elseif length(logs) >= node.settings.max_attempts
            "exhausted"
        elseif any(value -> value["status"] == "running", logs)
            "indeterminate"
        else
            "retrying"
        end
        Dict("id" => id, "status" => status, "work" => requests, "cancellation_requested" => !isempty(cancellations), "results" => isempty(pending) ? data : Any[], "pending_results" => pending, "attempts" => logs)
    end
end

function await(node::Node, id; seconds=node.settings.wait_seconds)
    deadline = clock() + seconds
    result = outcome(node, id)
    for _ in Iterators.takewhile(_ -> isempty(result["results"]) && clock() < deadline, Iterators.repeated(node))
        sleep(min(node.settings.interval_seconds, max(zero(deadline), deadline - clock())))
        result = outcome(node, id)
    end
    result
end

function selected(node, work, view)
    if work.replayable && work.target == "auto"
        original = filter(peer -> peer.id == work.owner && peer.reachable && view.at - peer.observed <= view.freshness, view.peers)
        isempty(original) ? route(view, work.requirements; weights=node.settings.weights).selected : work.owner
    else
        work.owner
    end
end

function reserve!(node, work)
    access(node) do state
        content = inventory(node, state)
        peer = localpeer(node, state, content)
        view = snapshot(node, state, content)
        attempts = [JSON.parse(String(value.bytes)) for value in records(node, state, "attempt/" * work.id * "/", content)]
        localattempts = filter(value -> value["peer"] == node.id, attempts)
        retry = work.replayable && length(attempts) < node.settings.max_attempts &&
            all(value -> time() - value["at"] >= node.settings.retry_seconds, localattempts)
        iscomplete = length(content.versions) == length(versions(node.store))
        isavailable = node.running[] && selected(node, work, view) == node.id && !haskey(state.active, work.id) && isempty(reasons(peer, work.requirements, view)) &&
            (work.replayable || iscomplete) && (isempty(attempts) || retry) && isempty(resultrecords(node, work.id, content)) &&
            isempty(records(node, state, "cancel/" * work.id, content)) && all(in(content.blocks), work.requirements.data)
        if isavailable
            attempt = string(uuid4())
            commit!(node.store, "attempt/" * work.id * "/" * attempt, bytes(Dict("attempt" => attempt, "peer" => node.id, "status" => "running", "at" => time())); author=node.id)
            state.active[work.id] = work.requirements
            get!(Progress, state.progress, work.id)
            state.tasks[work.id] = Threads.@spawn execute!(node, work, attempt)
            attempt
        else
            ""
        end
    end
end

function execute!(node, work, attempt)
    try
        try
            before = access(state -> Set(inventory(node, state).versions), node)
            value = node.execute(node, work)
            access(node) do state
                required = setdiff(inventory(node, state).versions, before)
                commit!(node.store, "result/" * work.id, bytes(Dict("attempt" => attempt, "peer" => node.id, "value" => value, "dependencies" => required)); parents=String[], author=node.id)
                commit!(node.store, "attempt/" * work.id * "/" * attempt, bytes(Dict("attempt" => attempt, "peer" => node.id, "status" => "complete", "at" => time())); author=node.id)
            end
        catch error
            access(node) do _
                commit!(node.store, "attempt/" * work.id * "/" * attempt,
                    bytes(Dict("attempt" => attempt, "peer" => node.id, "status" => "failed", "at" => time(), "error" => sprint(showerror, error))); author=node.id)
            end
        end
        repair!(node)
    finally
        access(state -> delete!(state.active, work.id), node)
    end
    work.id
end

function step!(node::Node)
    access(state -> filter!(entry -> !istaskdone(last(entry)), state.tasks), node)
    access(state -> prune!(node, state), node)
    for value in records(node, "task/")
        try
            work = Work(JSON.parse(String(value.bytes)))
            value.version.key == "task/" * work.id || throw(ArgumentError("Task address mismatch."))
            reserve!(node, work)
        catch error
            access(state -> state.failures[value.version.key] = sprint(showerror, error), node)
        end
    end
    status(node)
end

function maintain!(node)
    for _ in Iterators.takewhile(_ -> node.running[], Iterators.repeated(node))
        try
            repair!(node)
            step!(node)
        catch error
            access(state -> state.failures["maintenance"] = sprint(showerror, error), node)
        end
        sleep(node.settings.interval_seconds)
    end
    node.id
end

function start!(node::Node)
    node.running[] = true
    try
        server = HTTP.serve!(request -> respond(node, request), node.settings.bind, node.settings.port;
            max_body_bytes=node.settings.max_body_bytes, read_header_timeout=node.settings.timeout_seconds,
            read_timeout=node.settings.timeout_seconds, write_timeout=node.settings.timeout_seconds, idle_timeout=node.settings.timeout_seconds, invokelatest=true)
        node.server[] = server
        address = isempty(node.settings.advertise) ? string(HTTP.URI(; scheme="http", host=node.settings.bind, port=string(HTTP.port(server)))) : node.settings.advertise
        access(state -> state.endpoint = endpoint(address, node.settings), node)
        node.maintenance[] = Threads.@spawn maintain!(node)
    catch
        close(node)
        rethrow()
    end
    node
end

function settle!(node, task, key)
    try
        wait(task)
    catch error
        access(state -> state.failures[key] = sprint(showerror, error), node)
    end
    task
end

function Base.close(node::Node)
    node.running[] = false
    isassigned(node.server) && HTTP.forceclose(node.server[])
    isassigned(node.maintenance) && settle!(node, node.maintenance[], "maintenance")
    tasks = access(state -> collect(state.tasks), node)
    foreach(pair -> settle!(node, last(pair), "task/" * first(pair)), tasks)
    close(node.lease)
    node
end

response(value) = HTTP.Response(200, ["Content-Type" => "application/json"], canonical(value))

function respond(node, request::HTTP.Request)
    expected = digest("Bearer " * node.token)
    actual = digest(HTTP.header(request, "Authorization", ""))
    if expected != actual
        HTTP.Response(401)
    else
        try
            dispatch(node, Val(Symbol(request.method)), split(HTTP.URI(request.target).path, '/'; keepempty=false), Vector{UInt8}(request.body))
        catch error
            HTTP.Response(400, ["Content-Type" => "application/json"], canonical(Dict("error" => sprint(showerror, error))))
        end
    end
end

function dispatch(node, method, path, body)
    length(path) == 1 ? dispatch(node, method, Val(Symbol(only(path))), body) :
        length(path) == 2 && first(path) == "blocks" ? dispatch(node, method, Val(:block), last(path), body) : HTTP.Response(404)
end

dispatch(node, method, path::Val, body) = HTTP.Response(404)
dispatch(node, ::Val{:GET}, ::Val{:snapshot}, body) = response(status(node))
dispatch(node, ::Val{:GET}, ::Val{:block}, id, body) = HTTP.Response(200, access(_ -> read(node.store, checkedhash(id)), node))
dispatch(node, ::Val{:PUT}, ::Val{:block}, id, body) = response(Dict("hash" => access(_ -> put!(node.store, checkedhash(id), body), node)))

function dispatch(node, ::Val{:POST}, ::Val{:exchange}, body)
    value = JSON.parse(String(body))
    value["schema"] == 1 || throw(ArgumentError("Incompatible mesh protocol."))
    addresses = [String(value["peer"]["endpoint"]); String[value["endpoints"]...]]
    access(node) do state
        union!(state.endpoints, (endpoint(address, node.settings) for address in addresses))
        delete!(state.endpoints, state.endpoint)
        persist(joinpath(node.store.directory, "peers.json"), bytes(sort!(collect(state.endpoints))))
    end
    response(manifest(node))
end

function dispatch(node, ::Val{:POST}, ::Val{:versions}, body)
    pending = access(_ -> merge!(node.store, String[JSON.parse(String(body))...]), node)
    response(Dict("pending" => pending, "versions" => access(state -> inventory(node, state).versions, node)))
end

function dispatch(node, ::Val{:POST}, ::Val{:progress}, body)
    payload = JSON.parse(String(body))
    response(wire(progress(node, String(payload["id"]), Cursor(payload["cursor"]))))
end
