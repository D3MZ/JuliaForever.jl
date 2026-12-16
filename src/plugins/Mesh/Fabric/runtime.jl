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
    intervals = promote(float(values.scrub_seconds), float(values.interval_seconds), float(values.timeout_seconds), float(values.freshness_seconds), float(values.wait_seconds), float(values.restart_seconds))
    weights = Weights(; values.weights...)
    price = values.cost == "unknown" ? missing : float(values.cost)
    bind = values.allow_plaintext ? values.bind : loopback(values.bind)
    Settings(values.enabled, bind, values.port, String(values.advertise), String[values.seeds...], String(values.token_file),
        values.replicas, values.fanout, values.sync_batch, intervals[1:5]..., values.max_body_bytes, last(intervals), values.restart_attempts,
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
    data = canonical(value)
    Work(digest(data), String(value["owner"]), String(value["target"]), String(value["kind"]), canonical(value["payload"]),
        Requirements(value["requirements"]), value["replayable"]::Bool, float(value["created"]), String(value["nonce"]))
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
    endpoint::String
end

struct Node{E,S,T,L}
    id::String
    root::String
    store::Store
    settings::S
    token::String
    execute::E
    state::Base.Lockable{State{T},ReentrantLock}
    exchanges::ReentrantLock
    running::Threads.Atomic{Bool}
    server::Base.RefValue{HTTP.Server}
    maintenance::Base.RefValue{Task}
    lease::L
end

clock() = time_ns() / 1_000_000_000
bytes(value) = collect(codeunits(canonical(value)))

function access(operation, node::Node)
    lock(node.state) do state
        if state.epoch != node.store.index[].epoch
            foreach(replica -> reset!(replica, ""), values(state.replicas))
            state.epoch = node.store.index[].epoch
        end
        operation(state)
    end
end

function secret(path, create)
    isfile(path) || persist(path, collect(codeunits(create())))
    String(only(split(read(path, String))))
end

loopback(name) = only(filter(==(name), ("127.0.0.1", "localhost", "::1")))

function endpoint(address, settings)
    uri = HTTP.URI(address)
    plaintext = uri.scheme == "http" && (settings.allow_plaintext || uri.host in ("127.0.0.1", "localhost", "::1"))
    string(HTTP.URI(; scheme=plaintext ? "http" : "https", host=uri.host, port=uri.port))
end

function Node(root, directory, settings::Settings, execute)
    rootdirectory = mkpath(abspath(directory); mode=0o700)
    store = Store(rootdirectory)
    id = secret(joinpath(store.directory, "identity"), () -> string(uuid4()))
    tokenpath = isempty(settings.token_file) ? joinpath(store.directory, "token") : abspath(expanduser(settings.token_file))
    token = secret(tokenpath, () -> bytes2hex(rand(RandomDevice(), UInt8, 32)))
    knownpath = joinpath(store.directory, "peers.json")
    known = isfile(knownpath) ? String[JSON.parse(read(knownpath, String))...] : String[]
    addresses = Set(endpoint(value, settings) for value in union(settings.seeds, known))
    measure = zero(clock())
    state = State(Dict{String,Peer{typeof(measure)}}(), addresses, Dict{String,Replica}(), store.index[].epoch, 1, Dict{String,Requirements{typeof(measure)}}(), Dict{String,Task}(), Dict{String,Progress}(), "")
    lease = mkpidlock(joinpath(rootdirectory, "daemon.pid"); wait=false, mode=0o600)
    Node(id, abspath(root), store, settings, token, execute, Base.Lockable(state), ReentrantLock(), Threads.Atomic{Bool}(false), Ref{HTTP.Server}(), Ref{Task}(), lease)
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
    peers = collect(values(state.peers))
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
end

Change(value::AbstractVector) = Change(address(value[1]), value[2]::Bool)
SyncPage(value::AbstractDict) = SyncPage(String(value["epoch"]), Int(value["offset"]), Int(value["total"]), Change[Change(change) for change in value["changes"]])
through(page::SyncPage) = page.offset + length(page.changes)
blockids(page::SyncPage) = String[change.id for change in page.changes if !change.version]
versionids(page::SyncPage) = String[change.id for change in page.changes if change.version]
wire(page::SyncPage) = Dict("epoch" => page.epoch, "offset" => page.offset, "total" => page.total, "changes" => [(change.id, change.version) for change in page.changes])

function page(index::Index, cursor::SyncCursor, limit)
    offset = cursor.epoch == index.epoch ? cursor.offset : 0
    total = length(index.changes)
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
    remote = value["peer"]
    address = endpoint(String(remote["endpoint"]), node.settings)
    id = String(remote["id"])
    replica = replica!(state, address, epoch)
    peer = Peer(id, address, Capabilities(remote["capabilities"]), Int(remote["slots"]), Int64(remote["free_memory"]),
        float(elapsed), restorecost(remote["cost"]), clock(), true, replica.blocks)
    state.peers[peer.id] = peer
    delete!(state.peers, node.id)
    learn!(node, state, [address; String.(value["endpoints"])])
    peer
end

function manifest(state, replica, limit, fields::Pair...)
    Dict("schema" => 2, "cursor" => wire(SyncCursor(replica)), "limit" => limit, "endpoints" => sort!(collect(state.endpoints)), fields...)
end

function manifest(node::Node, state, address)
    manifest(state, get!(Replica, state.replicas, address), node.settings.sync_batch, "id" => node.id, "endpoint" => state.endpoint, "epoch" => node.store.index[].epoch)
end

function manifest(node::Node, state, request::AbstractDict)
    address = endpoint(String(request["endpoint"]), node.settings)
    limit = min(node.settings.sync_batch, Int(request["limit"]))
    learn!(node, state, [address; String.(request["endpoints"])])
    replica = replica!(state, address, String(request["epoch"]))
    delta = page(node.store.index[], SyncCursor(request["cursor"]), limit)
    manifest(state, replica, limit, "peer" => peerinfo(localpeer(node, state)), "page" => wire(delta))
end

function apply!(node, state, address, delta::SyncPage)
    replica = replica!(state, address, delta.epoch)
    merge!(node.store, versionids(delta))
    content = inventory(node, state)
    present(change) = change.id in (change.version ? content.versions : content.blocks)
    start = replica.offset - delta.offset
    accepted = Iterators.takewhile(present, Iterators.drop(delta.changes, max(start, 0)))
    if start >= 0
        for change in accepted
            push!(change.version ? replica.versions : replica.blocks, change.id)
            replica.offset += 1
        end
    end
    SyncCursor(replica)
end

function acknowledge!(state, address, delta, reply)
    cursor = SyncCursor(reply["cursor"])
    replica = replica!(state, address, String(reply["epoch"]))
    count = cursor.epoch == delta.epoch ? max(0, cursor.offset - delta.offset) : 0
    for change in Iterators.take(delta.changes, count)
        push!(change.version ? replica.versions : replica.blocks, change.id)
    end
    replica
end

function request(node, address, method, path, body=UInt8[])
    output = IOBuffer(; maxsize=node.settings.max_body_bytes)
    HTTP.request(method, endpoint(address, node.settings) * path,
        ["Authorization" => "Bearer " * node.token, "Content-Type" => "application/json"], body;
        connect_timeout=node.settings.timeout_seconds, request_timeout=node.settings.timeout_seconds,
        response_stream=output, max_decompressed_size=node.settings.max_body_bytes,
        retry=false, redirect=false, cookies=false)
    take!(output)
end

post(node, address, path, data) = JSON.parse(String(request(node, address, "POST", path, bytes(data))))

function exchange!(node::Node, address)
    started = clock()
    requestdata = access(state -> manifest(node, state, address), node)
    remote = post(node, address, "/exchange", requestdata)
    incoming = SyncPage(remote["page"])
    peer = access(state -> remember!(node, state, remote, clock() - started, incoming.epoch), node)
    missing = access(_ -> filter(id -> !haskey(node.store, id), blockids(incoming)), node)
    for id in missing
        payload = request(node, address, "GET", "/blocks/" * id)
        access(_ -> put!(node.store, payload), node)
    end
    access(state -> apply!(node, state, peer.endpoint, incoming), node)
    outgoing = access(_ -> page(node.store.index[], SyncCursor(remote["cursor"]), Int(remote["limit"])), node)
    if !isempty(outgoing.changes)
        offered = blockids(outgoing)
        missing = String.(post(node, address, "/missing", offered))
        for id in intersect(offered, missing)
            payload = access(_ -> read(node.store, id), node)
            request(node, address, "PUT", "/blocks/" * id, payload)
        end
        reply = post(node, address, "/delta", (; endpoint=requestdata["endpoint"], page=wire(outgoing)))
        access(state -> acknowledge!(state, peer.endpoint, outgoing, reply), node)
    end
    (through(incoming) < incoming.total || through(outgoing) < outgoing.total) && notify(node.store.changed)
    peer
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
    lock(node.exchanges) do
        addresses = access(state -> neighbors!(state, node.settings.fanout, target), node)
        @sync for address in addresses
            Threads.@spawn exchange!(node, address)
        end
    end
    node
end

function receipt(node, record::Version)
    access(node) do state
        islocal = record.id in inventory(node, state).versions
        confirmed = [fill(node.id, Int(islocal)); sort!([peer.id for peer in values(state.peers) if peer.reachable && clock() - peer.observed <= node.settings.freshness_seconds &&
            record.id in state.replicas[peer.endpoint].versions])]
        Dict("version" => record.id, "locally_durable" => islocal, "confirmed_peers" => confirmed, "replicas" => length(confirmed),
            "desired_replicas" => node.settings.replicas, "repair_deficit" => max(0, node.settings.replicas - length(confirmed)))
    end
end

function status(node::Node)
    view = snapshot(node)
    access(node) do state
        Dict("id" => node.id, "endpoint" => state.endpoint, "snapshot" => wire(view), "active" => sort!(collect(keys(state.active))),
            "versions" => length(node.store.index[].registered), "blocks" => length(node.store.index[].blocks),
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
    readmemory(store, heads(selected))
end

records(node, prefix) = access(state -> records(node, state, prefix), node)

function resultrecords(node, id, content)
    readmemory(node.store, heads(filter(record -> record.id in content.blocks && record.value in content.blocks, entries(node.store, "result/" * id))))
end

function outcome(node::Node, id)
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
        else
            "indeterminate"
        end
        Dict("id" => id, "status" => status, "work" => requests, "cancellation_requested" => !isempty(cancellations), "results" => isempty(pending) ? data : Any[], "pending_results" => pending, "attempts" => logs)
    end
end

function ispending(result)
    status = result["status"]
    status in ("pending", "running", "replicating", "retrying") ||
        status == "indeterminate" && any(attempt -> attempt["status"] == "running", result["attempts"])
end

function await(node::Node, id; seconds=node.settings.wait_seconds, active=Returns(true), poll=identity)
    deadline = clock() + seconds
    result = outcome(node, id)
    cursor = Cursor()
    while ispending(result) && active() && clock() < deadline
        cursor = poll(cursor)
        sleep(min(node.settings.interval_seconds, max(zero(deadline), deadline - clock())))
        result = outcome(node, id)
    end
    poll(cursor)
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
        attempts = records(node, state, "attempt/" * work.id * "/", content)
        iscomplete = length(content.versions) == length(node.store.index[].registered)
        isavailable = node.running[] && selected(node, work, view) == node.id && !haskey(state.active, work.id) && isempty(reasons(peer, work.requirements, view)) &&
            (work.replayable || iscomplete) && isempty(attempts) && isempty(resultrecords(node, work.id, content)) &&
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
        before = access(state -> Set(inventory(node, state).versions), node)
        value = node.execute(node, work)
        access(node) do state
            required = sort!(collect(setdiff(inventory(node, state).versions, before)))
            commit!(node.store, "result/" * work.id, bytes(Dict("attempt" => attempt, "peer" => node.id, "value" => value, "dependencies" => required)); parents=String[], author=node.id)
            commit!(node.store, "attempt/" * work.id * "/" * attempt, bytes(Dict("attempt" => attempt, "peer" => node.id, "status" => "complete", "at" => time())); author=node.id)
        end
        repair!(node)
    finally
        access(state -> delete!(state.active, work.id), node)
    end
    work.id
end

function step!(node::Node)
    finished = access(node) do state
        prune!(node, state)
        ids = [id for (id, task) in state.tasks if istaskdone(task)]
        [pop!(state.tasks, id) for id in ids]
    end
    foreach(wait, finished)
    jobs = access(_ -> collect(node.store.index[].jobs), node)
    for id in jobs, value in records(node, "task/" * id)
        work = Work(JSON.parse(value.bytes))
        reserve!(node, work)
    end
    node
end

function maintain!(node)
    timer = Timer(_ -> notify(node.store.changed), node.settings.interval_seconds; interval=node.settings.interval_seconds)
    lastscrub = clock()
    try
        while node.running[]
            if clock() - lastscrub >= node.settings.scrub_seconds
                access(_ -> scrub!(node.store), node)
                lastscrub = clock()
            end
            repair!(node)
            step!(node)
            wait(node.store.changed)
        end
    finally
        close(timer)
    end
    node.id
end

function start!(node::Node)
    server = HTTP.serve!(request -> respond(node, request), node.settings.bind, node.settings.port;
        max_body_bytes=node.settings.max_body_bytes, read_header_timeout=node.settings.timeout_seconds,
        read_timeout=node.settings.timeout_seconds, write_timeout=node.settings.timeout_seconds, idle_timeout=node.settings.timeout_seconds, invokelatest=true)
    node.server[] = server
    address = isempty(node.settings.advertise) ? string(HTTP.URI(; scheme="http", host=node.settings.bind, port=string(HTTP.port(server)))) : node.settings.advertise
    access(state -> state.endpoint = endpoint(address, node.settings), node)
    node.running[] = true
    node.maintenance[] = Threads.@spawn maintain!(node)
    node
end

function stop!(node::Node)
    node.running[] = false
    notify(node.store.changed)
    isassigned(node.server) && HTTP.forceclose(node.server[])
    isassigned(node.maintenance) && wait(node.maintenance[])
    foreach(wait, access(state -> collect(values(state.tasks)), node))
    node
end

function Base.close(node::Node)
    try
        node.running[] && stop!(node)
    finally
        close(node.lease)
    end
    node
end

response(value) = HTTP.Response(200, ["Content-Type" => "application/json"], canonical(value))

function respond(node, request::HTTP.Request)
    expected = digest("Bearer " * node.token)
    actual = digest(HTTP.header(request, "Authorization", ""))
    if expected != actual
        HTTP.Response(401)
    else
        dispatch(node, Val(Symbol(request.method)), split(HTTP.URI(request.target).path, '/'; keepempty=false), Vector{UInt8}(request.body))
    end
end

function dispatch(node, method, path, body)
    length(path) == 1 ? dispatch(node, method, Val(Symbol(only(path))), body) :
        length(path) == 2 && first(path) == "blocks" ? dispatch(node, method, Val(:block), last(path), body) : HTTP.Response(404)
end

dispatch(node, method, path::Val, body) = HTTP.Response(404)
dispatch(node, ::Val{:GET}, ::Val{:snapshot}, body) = response(status(node))
dispatch(node, ::Val{:GET}, ::Val{:block}, id, body) = HTTP.Response(200, access(_ -> read(node.store, id), node))
dispatch(node, ::Val{:PUT}, ::Val{:block}, id, body) = response(Dict("hash" => access(_ -> put!(node.store, body), node)))

function dispatch(node, ::Val{:POST}, ::Val{:exchange}, body)
    value = JSON.parse(String(body))
    response(access(state -> manifest(node, state, value), node))
end

function dispatch(node, ::Val{:POST}, ::Val{:missing}, body)
    ids = Base.first(address.(JSON.parse(body)), node.settings.sync_batch)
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
