struct Version
    id::String
    key::String
    value::String
    parents::Vector{String}
    author::String
    deleted::Bool
end

struct Change
    id::String
    version::Bool
end

struct Index
    epoch::String
    blocks::Set{String}
    registered::Set{String}
    records::Dict{String,Version}
    bykey::Dict{String,Vector{String}}
    complete::Set{String}
    dependencies::Dict{String,Vector{String}}
    waiting::Dict{String,Set{String}}
    dependents::Dict{String,Vector{String}}
    changes::Vector{Change}
    jobs::Set{String}
end

Index() = Index(string(uuid4()), Set{String}(), Set{String}(), Dict{String,Version}(), Dict{String,Vector{String}}(), Set{String}(),
    Dict{String,Vector{String}}(), Dict{String,Set{String}}(), Dict{String,Vector{String}}(), Change[], Set{String}())

struct Store
    directory::String
    index::Base.RefValue{Index}
    changed::Base.Event
    function Store(directory::AbstractString)
        root = abspath(directory)
        foreach(path -> mkpath(path; mode=0o700), (root, joinpath(root, "blocks"), joinpath(root, "versions")))
        store = new(root, Ref(Index()), Base.Event(true))
        scrub!(store)
    end
end

digest(bytes) = bytes2hex(SHA.sha256(bytes))
ishash(id) = id isa AbstractString && occursin(r"\A[0-9a-f]{64}\z", id)
address(id) = bytes2hex(collect(convert(NTuple{32,UInt8}, Tuple(hex2bytes(id)))))

canonical(value::Union{Nothing,Bool,Integer,AbstractFloat,AbstractString}) = JSON.json(value)
canonical(value::Symbol) = canonical(string(value))
canonical(value::Union{Tuple,AbstractVector}) = "[" * join(canonical.(value), ',') * "]"
canonical(value::NamedTuple) = canonical(Dict(string(key) => entry for (key, entry) in pairs(value)))
function canonical(value::AbstractDict)
    names = sort!(collect(keys(value)); by=string)
    "{" * join((canonical(string(key)) * ":" * canonical(value[key]) for key in names), ',') * "}"
end

function persist(path, bytes)
    mktemp(dirname(path)) do temporary, io
        close(io)
        file = Base.Filesystem.open(temporary, Base.JL_O_WRONLY | Base.JL_O_SYNC)
        try
            write(file, bytes)
        finally
            close(file)
        end
        Base.Filesystem.rename(temporary, path)
    end
    path
end

blockpath(store::Store, id) = joinpath(store.directory, "blocks", address(id))
versionpath(store::Store, id) = joinpath(store.directory, "versions", address(id))
Base.haskey(store::Store, id::AbstractString) = id in store.index[].blocks
blocks(store::Store) = sort!(collect(store.index[].blocks))
versions(store::Store) = sort!(collect(store.index[].registered))
diskids(store, name) = sort!(filter(ishash, readdir(joinpath(store.directory, name))))

function index!(index::Index, id::String)
    push!(index.blocks, id)
    push!(index.changes, Change(id, false))
    id
end

function Base.put!(store::Store, bytes::Vector{UInt8})
    id = digest(bytes)
    if !haskey(store, id)
        persist(blockpath(store, id), bytes)
        index!(store.index[], id)
        notify(store.changed)
    end
    id
end

Base.read(store::Store, id::AbstractString) = read(blockpath(store, id))

function Version(id::AbstractString, payload::AbstractDict)
    parents = String[address(parent) for parent in payload["parents"]]
    Version(address(id), payload["key"], address(payload["value"]), parents, payload["author"], payload["deleted"])
end

function version(store::Store, id::AbstractString)
    get(store.index[].records, id) do
        Version(id, JSON.parse(String(read(store, id))))
    end
end

function dependencies(store, record::Version)
    get(store.index[].dependencies, record.id) do
        dependencies(store, record, Val(startswith(record.key, "result/")))
    end
end

dependencies(store, record, ::Val{false}) = String[]

function dependencies(store, record, ::Val{true})
    payload = JSON.parse(read(store, record.value))
    String[address(id) for id in get(payload, "dependencies", String[])]
end

function markwork!(index, record::Version)
    key = record.key
    if startswith(key, "task/")
        id = String(chopprefix(key, "task/"))
        !haskey(index.bykey, "result/" * id) && !haskey(index.bykey, "cancel/" * id) && push!(index.jobs, id)
    elseif startswith(key, "result/") || startswith(key, "cancel/")
        delete!(index.jobs, String(last(split(key, '/'; limit=2))))
    end
    index
end

function promote!(index::Index, id)
    ready = [id]
    for current in ready
        delete!(index.waiting, current)
        push!(index.complete, current)
        push!(index.changes, Change(current, true))
        markwork!(index, index.records[current])
        for dependent in pop!(index.dependents, current, String[])
            remaining = index.waiting[dependent]
            delete!(remaining, current)
            isempty(remaining) && push!(ready, dependent)
        end
    end
    index
end

function index!(index::Index, store, record::Version)
    index.records[record.id] = record
    push!(get!(Vector{String}, index.bykey, record.key), record.id)
    deps = dependencies(store, record, Val(startswith(record.key, "result/")))
    index.dependencies[record.id] = deps
    missing = setdiff(Set([record.parents; deps]), index.complete)
    index.waiting[record.id] = missing
    foreach(id -> push!(get!(Vector{String}, index.dependents, id), record.id), missing)
    isempty(missing) && promote!(index, record.id)
    record
end

function scrub!(store::Store)
    previous, index = store.index[], Index()
    blocks = diskids(store, "blocks")
    foreach(id -> index!(index, id), blocks)
    union!(index.registered, diskids(store, "versions"))
    if index.blocks != previous.blocks || index.registered != previous.registered
        for id in sort!(collect(index.registered))
            index!(index, store, Version(id, JSON.parse(read(store, id))))
        end
        store.index[] = index
        notify(store.changed)
    end
    store
end

function ingest!(store::Store, id::AbstractString)
    record = version(store, id)
    index = store.index[]
    if id ∉ index.registered
        persist(versionpath(store, id), UInt8[])
        push!(index.registered, id)
        index!(index, store, record)
        notify(store.changed)
    end
    record
end

function commit!(store::Store, key::AbstractString, bytes::Vector{UInt8}; parents=[entry.id for entry in heads(store, key)], author::AbstractString, deleted::Bool=false)
    value = put!(store, bytes)
    payload = canonical((; kind="memory", schema=1, key=String(key), value, parents=sort!(unique(String.(parents))), author=String(author), deleted))
    ingest!(store, put!(store, collect(codeunits(payload))))
end

entries(store::Store, key) = [store.index[].records[id] for id in get(store.index[].bykey, key, String[])]

heads(store::Store, key::AbstractString) = heads(entries(store, key))

function heads(records)
    superseded = Set(parent for record in records for parent in record.parents)
    filter(record -> record.id ∉ superseded, records)
end

struct MemoryValue
    version::Version
    bytes::Vector{UInt8}
end

readmemory(store::Store, key::AbstractString) = readmemory(store, heads(store, key))
readmemory(store::Store, records::AbstractVector) = [MemoryValue(record, read(store, record.value)) for record in records]

Base.keys(store::Store) = sort!(collect(keys(store.index[].bykey)))
isready(store::Store, record::Version) = haskey(store, record.value) && all(id -> id in store.index[].registered && store.index[].records[id].key == record.key, record.parents)

function Base.merge!(store::Store, ids::AbstractVector{<:AbstractString})
    pending = setdiff(address.(ids), store.index[].registered)
    available(id) = haskey(store, id) && isready(store, version(store, id))
    ready = filter(available, pending)
    while !isempty(ready)
        foreach(id -> ingest!(store, id), ready)
        setdiff!(pending, ready)
        ready = filter(available, pending)
    end
    sort!(pending)
end
