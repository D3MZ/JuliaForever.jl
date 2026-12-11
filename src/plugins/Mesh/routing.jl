struct Capabilities
    os::String
    architecture::String
    threads::Int
    memory::Int64
    free_memory::Int64
    runtimes::Dict{String,String}
    tags::Vector{String}
    project::String
    workspace::String
    function Capabilities(os, architecture, threads, memory, free_memory, runtimes, tags, project, workspace)
        threads > 0 && min(memory, free_memory) >= 0 || throw(ArgumentError("Machine capacity must have positive threads and nonnegative memory."))
        all(!isempty, (os, architecture)) || throw(ArgumentError("Machine operating system and architecture are required."))
        new(os, architecture, threads, memory, free_memory, runtimes, tags, project, workspace)
    end
end

runtime(::Val{Name}) where Name = Sys.which(string(Name))
runtime(::Val{:julia}) = first(Base.julia_cmd().exec)
systemname(::Val{Name}) where Name = lowercase(string(Name))
systemname(::Val{:NT}) = "windows"
systemname(::Val{:Darwin}) = "macos"

function assess(root; runtimes, tags, workspace)
    executables = Dict{String,String}(name => path for name in runtimes for path in (runtime(Val(Symbol(name))),) if path !== nothing)
    manifests = filter(isfile, [joinpath(root, "Project.toml"), joinpath(root, "Manifest.toml")])
    fingerprint = bytes2hex(SHA.sha256(join((basename(path) * "\n" * read(path, String) for path in manifests), "\n")))
    Capabilities(systemname(Val(Sys.KERNEL)), string(Sys.ARCH), Sys.CPU_THREADS, Int64(Sys.total_memory()), Int64(Sys.free_memory()), executables, sort!(unique!(String.(collect(tags)))), fingerprint, workspace)
end

blockset(blocks::Set{String}) = blocks
blockset(blocks) = Set{String}(blocks)

struct Peer{T<:AbstractFloat}
    id::String
    endpoint::String
    capabilities::Capabilities
    slots::Int
    free_memory::Int64
    latency::T
    cost::Union{Missing,T}
    observed::T
    reachable::Bool
    blocks::Set{String}
    function Peer(id, endpoint, capabilities, slots, free_memory, latency::T, cost::Union{Missing,T}, observed::T, reachable, blocks) where {T<:AbstractFloat}
        !isempty(id) && slots >= 0 && free_memory >= 0 || throw(ArgumentError("A peer needs an identity and nonnegative available capacity."))
        isfinite(latency) && latency >= zero(latency) && isfinite(observed) || throw(ArgumentError("Peer observations must be finite; latency must be nonnegative."))
        ismissing(cost) || isfinite(cost) && cost >= zero(cost) || throw(ArgumentError("Peer cost must be unknown or finite and nonnegative."))
        new{T}(id, endpoint, capabilities, slots, free_memory, latency, cost, observed, reachable, blockset(blocks))
    end
end

Base.copy(peer::Peer) = Peer(peer.id, peer.endpoint, peer.capabilities, peer.slots, peer.free_memory, peer.latency, peer.cost, peer.observed, peer.reachable, copy(peer.blocks))

struct Snapshot{T<:AbstractFloat}
    peers::Vector{Peer{T}}
    at::T
    freshness::T
    function Snapshot(peers::Vector{Peer{T}}, at::T, freshness::T) where {T<:AbstractFloat}
        isfinite(at) && isfinite(freshness) && freshness >= zero(freshness) || throw(ArgumentError("Snapshot time and freshness must be finite; freshness must be nonnegative."))
        length(unique(peer.id for peer in peers)) == length(peers) || throw(ArgumentError("Snapshot peer identities must be unique."))
        new{T}(peers, at, freshness)
    end
end

struct Requirements{T<:AbstractFloat}
    capabilities::Vector{String}
    os::String
    architecture::String
    threads::Int
    memory::Int64
    data::Vector{String}
    maxcost::Union{Missing,T}
    workspace::String
    project::String
end

function Requirements(; capabilities=String[], os="", architecture="", threads=1, memory=0, data=String[], maxcost=missing, workspace="", project="")
    threads >= 0 && memory >= 0 || throw(ArgumentError("Task threads and memory must be nonnegative."))
    ismissing(maxcost) || isfinite(maxcost) && maxcost >= zero(maxcost) || throw(ArgumentError("Maximum cost must be finite and nonnegative."))
    measure = float(coalesce(maxcost, zero(time())))
    Requirements{typeof(measure)}(String.(collect(capabilities)), String(os), String(architecture), Int(threads), Int64(memory), String.(collect(data)), ismissing(maxcost) ? missing : measure, String(workspace), String(project))
end

struct Weights{T<:AbstractFloat}
    capacity::T
    latency::T
    locality::T
    cost::T
end

function Weights(; capacity, latency, locality, cost)
    values = promote(float(capacity), float(latency), float(locality), float(cost))
    all(value -> isfinite(value) && value >= zero(value), values) && sum(values) > zero(first(values)) || throw(ArgumentError("Routing weights must be finite, nonnegative, and not all zero."))
    Weights(values...)
end

struct RouteScore{T<:AbstractFloat}
    peer::String
    capacity::T
    latency::T
    locality::T
    cost::T
    total::T
    costknown::Bool
    eligible::Bool
    reasons::Vector{String}
end

struct Route{T<:AbstractFloat}
    selected::String
    candidates::Vector{RouteScore{T}}
    reason::String
end

costallowed(::Missing, ::Missing) = true
costallowed(cost, ::Missing) = true
costallowed(::Missing, maximum::Real) = false
costallowed(cost::Real, maximum::Real) = cost <= maximum
matches(actual, expected) = isempty(expected) || actual == expected

function reasons(peer::Peer, requirement::Requirements, snapshot::Snapshot)
    capabilities = peer.capabilities
    available = union(capabilities.tags, collect(keys(capabilities.runtimes)))
    checks = (
        peer.reachable => "unreachable",
        zero(snapshot.at) <= snapshot.at - peer.observed <= snapshot.freshness => "stale observation",
        matches(capabilities.os, requirement.os) => "operating system",
        matches(capabilities.architecture, requirement.architecture) => "architecture",
        matches(capabilities.workspace, requirement.workspace) => "workspace",
        matches(capabilities.project, requirement.project) => "project fingerprint",
        all(in(available), requirement.capabilities) => "capability",
        min(capabilities.threads, peer.slots) >= requirement.threads => "capacity",
        peer.free_memory >= requirement.memory => "memory",
        costallowed(peer.cost, requirement.maxcost) => "cost unavailable or exceeds maximum",
    )
    String[reason for (isavailable, reason) in checks if !isavailable]
end

inversemeasure(value) = inv(one(value) + value)
costscore(::Missing, unit) = zero(unit)
costscore(cost::Real, unit) = oftype(unit, inversemeasure(cost))

function score(peer::Peer, requirement::Requirements, snapshot::Snapshot, weights::Weights)
    excluded = reasons(peer, requirement, snapshot)
    unit = one(weights.capacity)
    capacity = oftype(unit, min(peer.capabilities.threads, peer.slots) / peer.capabilities.threads)
    latency = oftype(unit, inversemeasure(max(zero(peer.latency), peer.latency)))
    locality = oftype(unit, count(in(peer.blocks), requirement.data) / max(1, length(requirement.data)))
    cost = costscore(peer.cost, unit)
    total = (weights.capacity * capacity + weights.latency * latency + weights.locality * locality + weights.cost * cost) / (weights.capacity + weights.latency + weights.locality + weights.cost)
    RouteScore(peer.id, capacity, latency, locality, cost, total, !ismissing(peer.cost), isempty(excluded), excluded)
end

function route(snapshot::Snapshot, requirement::Requirements; target="auto", weights)
    candidates = sort!([score(peer, requirement, snapshot, weights) for peer in snapshot.peers]; by=value -> (-value.total, value.peer))
    eligible = filter(value -> value.eligible && (target == "auto" || value.peer == target), candidates)
    selected = isempty(eligible) ? "" : first(eligible).peer
    reason = isempty(eligible) ? (target == "auto" ? "No eligible peer." : "Requested peer is absent or ineligible.") : ""
    Route(selected, candidates, reason)
end

function wire(capabilities::Capabilities)
    Dict("os" => capabilities.os, "architecture" => capabilities.architecture, "threads" => capabilities.threads, "memory" => capabilities.memory,
        "free_memory" => capabilities.free_memory, "runtimes" => capabilities.runtimes, "tags" => capabilities.tags, "project" => capabilities.project, "workspace" => capabilities.workspace)
end

function Capabilities(value::AbstractDict)
    Capabilities(String(value["os"]), String(value["architecture"]), Int(value["threads"]), Int64(value["memory"]), Int64(value["free_memory"]),
        Dict{String,String}(value["runtimes"]), String.(value["tags"]), String(value["project"]), String(value["workspace"]))
end

wire(requirement::Requirements) = Dict("capabilities" => requirement.capabilities, "os" => requirement.os, "architecture" => requirement.architecture,
    "threads" => requirement.threads, "memory" => requirement.memory, "data" => requirement.data, "maxcost" => replacecost(requirement.maxcost), "workspace" => requirement.workspace, "project" => requirement.project)

function Requirements(value::AbstractDict)
    Requirements(; capabilities=value["capabilities"], os=value["os"], architecture=value["architecture"], threads=value["threads"], memory=value["memory"],
        data=value["data"], maxcost=restorecost(value["maxcost"]), workspace=value["workspace"], project=value["project"])
end

replacecost(::Missing) = nothing
replacecost(cost::Real) = cost
restorecost(::Nothing) = missing
restorecost(cost::Real) = cost

peerinfo(peer::Peer) = Dict("id" => peer.id, "endpoint" => peer.endpoint, "capabilities" => wire(peer.capabilities), "slots" => peer.slots, "free_memory" => peer.free_memory,
    "latency" => peer.latency, "cost" => replacecost(peer.cost), "observed" => peer.observed, "reachable" => peer.reachable)
wire(peer::Peer) = merge(peerinfo(peer), Dict("blocks" => sort!(collect(peer.blocks))))

wire(snapshot::Snapshot) = Dict("peers" => wire.(snapshot.peers), "at" => snapshot.at, "freshness" => snapshot.freshness)
wire(value::RouteScore) = Dict("peer" => value.peer, "capacity" => value.capacity, "latency" => value.latency, "locality" => value.locality, "cost" => value.cost,
    "total" => value.total, "costknown" => value.costknown, "eligible" => value.eligible, "reasons" => value.reasons)
wire(value::Route) = Dict("selected" => value.selected, "candidates" => wire.(value.candidates), "reason" => value.reason)
