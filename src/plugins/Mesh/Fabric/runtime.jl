struct Settings{T,W}
    enabled::Bool
    bind::String
    port::Int
    advertise::String
    seeds::Vector{String}
    token_file::String
    replicas::Int
    fanout::Int
    sync_batch::Int
    scrub_seconds::T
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
    intervals = float.((values.interval_seconds, values.timeout_seconds, values.freshness_seconds, values.wait_seconds, values.retry_seconds, values.restart_seconds, values.scrub_seconds))
    all(value -> isfinite(value) && value > zero(value), intervals) || throw(ArgumentError("Mesh intervals must be positive and finite."))
    min(values.replicas, values.fanout, values.sync_batch, values.max_body_bytes, values.max_attempts, values.restart_attempts) > 0 || throw(ArgumentError("Mesh redundancy and limits must be positive."))
    0 <= values.port <= 65535 || throw(ArgumentError("Invalid mesh port."))
    all(role -> role in ("files", "shell"), values.auto_tools) || throw(ArgumentError("Automatic tool routing supports files and shell; stateful roles retain their native owner."))
    values.allow_plaintext || values.bind in ("127.0.0.1", "::1", "localhost") || throw(ArgumentError("Bind to loopback behind TLS, or explicitly enable plaintext for an encrypted private overlay."))
    weights = Weights(; values.weights...)
    price = values.cost == "unknown" ? missing : float(values.cost)
    ismissing(price) || isfinite(price) && price >= zero(price) || throw(ArgumentError("Mesh cost must be nonnegative or unknown."))
    Settings(values.enabled, String(values.bind), values.port, String(values.advertise), String[values.seeds...], String(values.token_file),
        values.replicas, values.fanout, values.sync_batch, intervals[7], intervals[1], intervals[2], intervals[3], intervals[4], values.max_body_bytes, values.max_attempts, intervals[5], intervals[6], values.restart_attempts,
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

mutable struct Replica
    epoch::String
    offset::Int
    blocks::Set{String}
    versions::Set{String}
end

Replica() = Replica("", 0, Set{String}(), Set{String}())

function reset!(replica::Replica, epoch)
    replica.epoch = epoch
    replica.offset = 0
    empty!(replica.blocks)
    empty!(replica.versions)
    replica
end

mutable struct State{T}
    peers::Dict{String,Peer{T}}
    endpoints::Set{String}
    replicas::Dict{String,Replica}
    epoch::String
    rotation::Int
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
    exchanges::Channel{Nothing}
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
        if state.epoch != node.store.index[].epoch
            foreach(replica -> reset!(replica, ""), values(state.replicas))
            state.epoch = node.store.index[].epoch
        end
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
    rootdirectory = mkpath(abspath(directory); mode=0o700)
    lease = Lease(joinpath(rootdirectory, "daemon.lock"))
    try
        store = Store(rootdirectory)
        id = secret(joinpath(store.directory, "identity"), () -> string(uuid4()))
        tokenpath = isempty(settings.token_file) ? joinpath(store.directory, "token") : abspath(expanduser(settings.token_file))
        token = secret(tokenpath, () -> bytes2hex(rand(RandomDevice(), UInt8, 32)))
        ncodeunits(token) >= 32 || throw(ArgumentError("Mesh credentials must contain at least 32 bytes."))
        knownpath = joinpath(store.directory, "peers.json")
        known = isfile(knownpath) ? String[JSON.parse(read(knownpath, String))...] : String[]
        addresses = Set(endpoint(value, settings) for value in union(settings.seeds, known))
        measure = zero(clock())
        state = State(Dict{String,Peer{typeof(measure)}}(), addresses, Dict{String,Replica}(), store.index[].epoch, 1, Dict{String,Requirements{typeof(measure)}}(), Dict{String,Task}(), Dict{String,Progress}(), Dict{String,String}(), "")
        channel = Channel{typeof(state)}(1)
        put!(channel, state)
        exchanges = Channel{Nothing}(1)
        put!(exchanges, nothing)
        Node(id, abspath(root), store, settings, token, execute, channel, exchanges, Threads.Atomic{Bool}(false), Ref{HTTP.Server}(), Ref{Task}(), lease)
    catch
        close(lease)
        rethrow()
    end
end

struct Inventory
    blocks::Set{String}
    versions::Set{String}
end

inventory(node, state) = Inventory(node.store.index[].blocks, node.store.index[].complete)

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

function snapshot(node::Node)
    access(node) do state
        view = snapshot(node, state)
        Snapshot(copy.(view.peers), view.at, view.freshness)
    end
end

struct SyncCursor
    epoch::String
    offset::Int
end

SyncCursor(value::AbstractDict) = SyncCursor(String(value["epoch"]), Int(value["offset"]))
SyncCursor(replica::Replica) = SyncCursor(replica.epoch, replica.offset)
wire(cursor::SyncCursor) = Dict("epoch" => cursor.epoch, "offset" => cursor.offset)

struct SyncPage
    epoch::String
    offset::Int
    total::Int
    changes::Vector{Change}
    function SyncPage(epoch, offset, total, changes)
        0 <= offset <= offset + length(changes) <= total || throw(ArgumentError("Invalid mesh delta range."))
        new(epoch, offset, total, changes)
    end
end

Change(value::AbstractVector) = Change(checkedhash(value[1]), value[2]::Bool)
SyncPage(value::AbstractDict) = SyncPage(String(value["epoch"]), Int(value["offset"]), Int(value["total"]), Change[Change(change) for change in value["changes"]])
through(page::SyncPage) = page.offset + length(page.changes)
blockids(page::SyncPage) = String[change.id for change in page.changes if !change.version]
versionids(page::SyncPage) = String[change.id for change in page.changes if change.version]
wire(page::SyncPage) = Dict("epoch" => page.epoch, "offset" => page.offset, "total" => page.total, "changes" => [(change.id, change.version) for change in page.changes])

function page(index::Index, cursor::SyncCursor, limit)
    offset = cursor.epoch == index.epoch ? cursor.offset : 0
    total = length(index.changes)
    0 <= offset <= total || throw(ArgumentError("Mesh cursor exceeds its inventory."))
    SyncPage(index.epoch, offset, total, index.changes[(offset + 1):min(total, offset + limit)])
end

function replica!(state, address, epoch)
    replica = get!(Replica, state.replicas, address)
    replica.epoch == epoch ? replica : reset!(replica, epoch)
end

function learn!(node, state, addresses)
    previous = length(state.endpoints)
    union!(state.endpoints, (endpoint(address, node.settings) for address in addresses))
    delete!(state.endpoints, state.endpoint)
    if length(state.endpoints) != previous
        persist(joinpath(node.store.directory, "peers.json"), bytes(sort!(collect(state.endpoints))))
        notify(node.store.changed)
    end
    state
end

function remember!(node, state, value, elapsed, epoch)
    value["schema"] == 2 || throw(ArgumentError("Incompatible mesh protocol."))
    remote = value["peer"]
    address = endpoint(String(remote["endpoint"]), node.settings)
    remote["id"] != node.id || throw(ArgumentError("Peer identity is duplicated; each machine needs its own state directory."))
    replica = replica!(state, address, epoch)
    peer = Peer(String(remote["id"]), address, Capabilities(remote["capabilities"]), Int(remote["slots"]), Int64(remote["free_memory"]),
        float(elapsed), restorecost(remote["cost"]), clock(), true, replica.blocks)
    state.peers[peer.id] = peer
    learn!(node, state, [address; String.(value["endpoints"])])
    delete!(state.failures, address)
    peer
end

function manifest(node, state, address)
    Dict("schema" => 2, "id" => node.id, "endpoint" => state.endpoint, "endpoints" => sort!(collect(state.endpoints)),
        "epoch" => node.store.index[].epoch, "cursor" => wire(SyncCursor(get!(Replica, state.replicas, address))), "limit" => node.settings.sync_batch)
end

function manifest(node, state, request::AbstractDict)
    request["schema"] == 2 || throw(ArgumentError("Incompatible mesh protocol."))
    request["id"] != node.id || throw(ArgumentError("Duplicate peer identity."))
    address = endpoint(String(request["endpoint"]), node.settings)
    limit = min(node.settings.sync_batch, Int(request["limit"]))
    limit > 0 || throw(ArgumentError("Mesh delta limit must be positive."))
    learn!(node, state, [address; String.(request["endpoints"])])
    replica = replica!(state, address, String(request["epoch"]))
    delta = page(node.store.index[], SyncCursor(request["cursor"]), limit)
    Dict("schema" => 2, "peer" => peerinfo(localpeer(node, state)), "endpoints" => sort!(collect(state.endpoints)),
        "page" => wire(delta), "cursor" => wire(SyncCursor(replica)), "limit" => limit)
end

function apply!(node, state, address, delta::SyncPage)
    replica = state.replicas[address]
    replica.epoch == delta.epoch && delta.offset <= replica.offset || throw(ArgumentError("Mesh delta cursor changed; reconcile again."))
    length(delta.changes) <= node.settings.sync_batch || throw(ArgumentError("Mesh delta exceeds the configured batch."))
    blocks = blockids(delta)
    versions = versionids(delta)
    all(id -> haskey(node.store, id), blocks) || throw(ArgumentError("Mesh delta has missing blocks."))
    merge!(node.store, versions)
    all(in(node.store.index[].complete), versions) || throw(ArgumentError("Mesh delta has incomplete version dependencies."))
    union!(replica.blocks, blocks)
    union!(replica.versions, versions)
    replica.offset = max(replica.offset, through(delta))
    SyncCursor(replica)
end

function acknowledge!(state, address, delta, reply)
    cursor = SyncCursor(reply["cursor"])
    cursor.epoch == delta.epoch && cursor.offset >= through(delta) || throw(ArgumentError("Peer did not acknowledge the mesh delta."))
    replica = replica!(state, address, String(reply["epoch"]))
    union!(replica.blocks, blockids(delta))
    union!(replica.versions, versionids(delta))
    replica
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
    requestdata = access(state -> manifest(node, state, address), node)
    remote = JSON.parse(String(request(node, address, "POST", "/exchange", bytes(requestdata))))
    incoming = SyncPage(remote["page"])
    peer = access(state -> remember!(node, state, remote, clock() - started, incoming.epoch), node)
    missing = access(_ -> filter(id -> !haskey(node.store, id), blockids(incoming)), node)
    for id in missing
        payload = request(node, address, "GET", "/blocks/" * id)
        access(_ -> put!(node.store, id, payload), node)
    end
    access(state -> apply!(node, state, peer.endpoint, incoming), node)
    outgoing = access(_ -> page(node.store.index[], SyncCursor(remote["cursor"]), Int(remote["limit"])), node)
    if !isempty(outgoing.changes)
        offered = blockids(outgoing)
        missing = String.(JSON.parse(String(request(node, address, "POST", "/missing", bytes(offered)))))
        issubset(missing, offered) || throw(ArgumentError("Peer requested unadvertised blocks."))
        for id in missing
            payload = access(_ -> read(node.store, id), node)
            request(node, address, "PUT", "/blocks/" * id, payload)
        end
        reply = JSON.parse(String(request(node, address, "POST", "/delta", bytes(Dict("endpoint" => requestdata["endpoint"], "page" => wire(outgoing))))))
        access(state -> acknowledge!(state, peer.endpoint, outgoing, reply), node)
    end
    (through(incoming) < incoming.total || through(outgoing) < outgoing.total) && notify(node.store.changed)
    peer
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

function neighbors!(state, fanout, target)
    addresses = sort!(collect(state.endpoints))
    preferred = String[address for address in addresses if address == target]
    candidates = filter(!=(target), addresses)
    count = min(length(candidates), fanout - length(preferred))
    selected = String[candidates[mod1(state.rotation + offset, length(candidates))] for offset in 0:(count - 1)]
    state.rotation = mod1(state.rotation + count, max(1, length(candidates)))
    [preferred; selected]
end

function repair!(node::Node; target="")
    take!(node.exchanges)
    try
        addresses = access(state -> neighbors!(state, node.settings.fanout, target), node)
        @sync for address in addresses
            Threads.@spawn try
                exchange!(node, address)
            catch error
                error isa InterruptException && rethrow()
                failure!(node, address, error)
            end
        end
    finally
        put!(node.exchanges, nothing)
    end
    node
end

function receipt(node, record::Version)
    access(node) do state
        islocal = record.id in inventory(node, state).versions
        confirmed = [fill(node.id, Int(islocal)); sort!([peer.id for peer in values(state.peers) if peer.reachable && clock() - peer.observed <= node.settings.freshness_seconds &&
            haskey(state.replicas, peer.endpoint) && record.id in state.replicas[peer.endpoint].versions])]
        Dict("version" => record.id, "locally_durable" => islocal, "confirmed_peers" => confirmed, "replicas" => length(confirmed),
            "desired_replicas" => node.settings.replicas, "repair_deficit" => max(0, node.settings.replicas - length(confirmed)))
    end
end

function status(node::Node)
    view = snapshot(node)
    access(node) do state
        Dict("id" => node.id, "endpoint" => state.endpoint, "snapshot" => wire(view), "active" => sort!(collect(keys(state.active))),
            "failures" => merge(node.store.index[].failures, state.failures), "versions" => length(node.store.index[].registered), "blocks" => length(node.store.index[].blocks),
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
        address = decision.selected == node.id ? "" : only(peer.endpoint for peer in view.peers if peer.id == decision.selected)
        repair!(node; target=address)
        step!(node)
        Dict("id" => work.id, "status" => "submitted", "route" => wire(decision), "snapshot" => wire(view), "durability" => receipt(node, record))
    end
end

function records(node, state, prefix, content=inventory(node, state))
    store = node.store
    keys = endswith(prefix, "/") ? filter(key -> startswith(key, prefix), collect(Base.keys(store.index[].bykey))) : (prefix,)
    selected = [record for key in keys for record in entries(store, key) if record.id in content.versions]
    superseded = Set(parent for record in selected for parent in record.parents)
    [MemoryValue(record, read(store, record.value)) for record in selected if record.id ∉ superseded]
end

records(node, prefix) = access(state -> records(node, state, prefix), node)

function resultrecords(node, id, content)
    selected = filter(record -> record.id in content.blocks && record.value in content.blocks, entries(node.store, "result/" * id))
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

function ispending(result)
    status = result["status"]
    status in ("pending", "running", "replicating", "retrying") ||
        status == "indeterminate" && any(attempt -> attempt["status"] == "running", result["attempts"])
end

function await(node::Node, id; seconds=node.settings.wait_seconds)
    deadline = clock() + seconds
    result = outcome(node, id)
    for _ in Iterators.takewhile(_ -> ispending(result) && clock() < deadline, Iterators.repeated(node))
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
        iscomplete = length(content.versions) == length(node.store.index[].registered)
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
                required = sort!(collect(setdiff(inventory(node, state).versions, before)))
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
    jobs = access(_ -> collect(node.store.index[].jobs), node)
    for id in jobs
        try
            for value in records(node, "task/" * id)
                work = Work(JSON.parse(String(value.bytes)))
                value.version.key == "task/" * work.id || throw(ArgumentError("Task address mismatch."))
                reserve!(node, work)
            end
        catch error
            error isa InterruptException && rethrow()
            access(state -> state.failures["task/" * id] = sprint(showerror, error), node)
        end
    end
    node
end

function maintain!(node)
    timer = Timer(_ -> notify(node.store.changed), node.settings.interval_seconds; interval=node.settings.interval_seconds)
    lastscrub = clock()
    try
        for _ in Iterators.takewhile(_ -> node.running[], Iterators.repeated(node))
            try
                if clock() - lastscrub >= node.settings.scrub_seconds
                    access(_ -> scrub!(node.store), node)
                    lastscrub = clock()
                end
                repair!(node)
                step!(node)
            catch error
                error isa InterruptException && rethrow()
                access(state -> state.failures["maintenance"] = sprint(showerror, error), node)
            end
            wait(node.store.changed)
        end
    finally
        close(timer)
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
        stop!(node)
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

function stop!(node::Node)
    node.running[] = false
    notify(node.store.changed)
    isassigned(node.server) && HTTP.forceclose(node.server[])
    isassigned(node.maintenance) && settle!(node, node.maintenance[], "maintenance")
    tasks = access(state -> collect(state.tasks), node)
    foreach(pair -> settle!(node, last(pair), "task/" * first(pair)), tasks)
    node
end

function Base.close(node::Node)
    node.running[] && stop!(node)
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
    response(access(state -> manifest(node, state, value), node))
end

function dispatch(node, ::Val{:POST}, ::Val{:missing}, body)
    ids = checkedhash.(JSON.parse(String(body)))
    length(ids) <= node.settings.sync_batch || throw(ArgumentError("Mesh delta exceeds the configured batch."))
    response(access(_ -> filter(id -> !haskey(node.store, id), ids), node))
end

function dispatch(node, ::Val{:POST}, ::Val{:delta}, body)
    value = JSON.parse(String(body))
    address = endpoint(String(value["endpoint"]), node.settings)
    delta = SyncPage(value["page"])
    reply = access(node) do state
        cursor = apply!(node, state, address, delta)
        Dict("epoch" => node.store.index[].epoch, "cursor" => wire(cursor))
    end
    response(reply)
end

function dispatch(node, ::Val{:POST}, ::Val{:progress}, body)
    payload = JSON.parse(String(body))
    response(wire(progress(node, String(payload["id"]), Cursor(payload["cursor"]))))
end
