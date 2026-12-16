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
    damaged::Set{String}
    failures::Dict{String,String}
    jobs::Set{String}
end

Index() = Index(string(uuid4()), Set{String}(), Set{String}(), Dict{String,Version}(), Dict{String,Vector{String}}(), Set{String}(),
    Dict{String,Vector{String}}(), Dict{String,Set{String}}(), Dict{String,Vector{String}}(), Change[], Set{String}(), Dict{String,String}(), Set{String}())

struct Store
    directory::String
    index::Base.RefValue{Index}
    changed::Base.Event
    function Store(directory::AbstractString)
        root = abspath(directory)
        foreach(path -> mkpath(path; mode=0o700), (root, joinpath(root, "blocks"), joinpath(root, "versions")))
        foreach(path -> syncdirectory(path, Val(Sys.iswindows())), (root, dirname(root)))
        store = new(root, Ref(Index()), Base.Event(true))
        scrub!(store)
    end
end

digest(bytes) = bytes2hex(SHA.sha256(bytes))
ishash(id) = id isa AbstractString && occursin(r"\A[0-9a-f]{64}\z", id)
function checkedhash(id)
    ishash(id) || throw(ArgumentError("Expected a lowercase SHA-256 address."))
    String(id)
end

canonical(value::Union{Nothing,Bool,Integer,AbstractString}) = JSON.json(value)
canonical(value::Symbol) = canonical(string(value))
function canonical(value::AbstractFloat)
    isfinite(value) || throw(ArgumentError("Mesh JSON requires finite numbers."))
    JSON.json(value)
end
canonical(value::Union{Tuple,AbstractVector}) = "[" * join(canonical.(value), ',') * "]"
canonical(value::NamedTuple) = canonical(Dict(string(key) => entry for (key, entry) in pairs(value)))
function canonical(value::AbstractDict)
    names = sort!(collect(keys(value)); by=string)
    length(unique(string.(names))) == length(names) || throw(ArgumentError("Duplicate JSON object keys."))
    "{" * join((canonical(string(key)) * ":" * canonical(value[key]) for key in names), ',') * "}"
end

function syncfile(io, ::Val{false})
    flush(io)
    Base.systemerror("fsync", ccall(:fsync, Cint, (Cint,), fd(io)) != 0)
    io
end

function syncfile(io, ::Val{true})
    flush(io)
    Base.systemerror("_commit", ccall(:_commit, Cint, (Cint,), fd(io)) != 0)
    io
end

function syncdirectory(path, ::Val{false})
    open(io -> syncfile(io, Val(false)), path)
    path
end
syncdirectory(path, ::Val{true}) = path

function durablemove(source, destination, ::Val{false})
    Base.Filesystem.rename(source, destination)
    syncdirectory(dirname(destination), Val(false))
    destination
end

@static Sys.iswindows() && function durablemove(source, destination, ::Val{true})
    sourcewide = transcode(UInt16, source * '\0')
    destinationwide = transcode(UInt16, destination * '\0')
    result = ccall((:MoveFileExW, "kernel32"), stdcall, Cint, (Ptr{UInt16}, Ptr{UInt16}, UInt32), sourcewide, destinationwide, UInt32(0x9))
    Base.windowserror("MoveFileExW", result == 0)
    destination
end

function persist(path, bytes)
    mktemp(dirname(path)) do temporary, io
        chmod(temporary, 0o600)
        write(io, bytes)
        syncfile(io, Val(Sys.iswindows()))
        close(io)
        durablemove(temporary, path, Val(Sys.iswindows()))
    end
    path
end

blockpath(store::Store, id) = joinpath(store.directory, "blocks", checkedhash(id))
versionpath(store::Store, id) = joinpath(store.directory, "versions", checkedhash(id))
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
        id in store.index[].damaged ? scrub!(store) : index!(store.index[], id)
        notify(store.changed)
    end
    id
end

function Base.put!(store::Store, id::AbstractString, bytes::Vector{UInt8})
    checkedhash(id) == digest(bytes) || throw(ArgumentError("Block digest mismatch."))
    put!(store, bytes)
end

function readblock(store, id)
    bytes = read(blockpath(store, id))
    digest(bytes) == id || throw(ArgumentError("Corrupt mesh block $id."))
    bytes
end

function Base.read(store::Store, id::AbstractString)
    try
        readblock(store, id)
    catch error
        error isa InterruptException && rethrow()
        haskey(store, id) && scrub!(store)
        rethrow()
    end
end

function Version(id::AbstractString, payload::AbstractDict)
    Set(keys(payload)) == Set(("kind", "schema", "key", "value", "parents", "author", "deleted")) || throw(ArgumentError("Invalid memory version fields."))
    payload["kind"] == "memory" && payload["schema"] isa Integer && !(payload["schema"] isa Bool) && payload["schema"] == 1 || throw(ArgumentError("Unsupported memory version schema."))
    payload["key"] isa String && payload["author"] isa String && payload["deleted"] isa Bool || throw(ArgumentError("Invalid memory version metadata."))
    payload["parents"] isa AbstractVector || throw(ArgumentError("Memory parents must be an array."))
    parents = checkedhash.(payload["parents"])
    issorted(parents) && allunique(parents) || throw(ArgumentError("Memory parents must be sorted and unique."))
    Version(checkedhash(id), payload["key"], checkedhash(payload["value"]), parents, payload["author"], payload["deleted"])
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
    payload = JSON.parse(String(readblock(store, record.value)))
    ids = get(payload, "dependencies", String[])
    ids isa AbstractVector || throw(ArgumentError("Result dependencies must be an array of version addresses."))
    String[checkedhash(id) for id in ids]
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
    if record.value in index.blocks
        deps = dependencies(store, record, Val(startswith(record.key, "result/")))
        index.dependencies[record.id] = deps
        missing = setdiff(Set([record.parents; deps]), index.complete)
        index.waiting[record.id] = missing
        foreach(id -> push!(get!(Vector{String}, index.dependents, id), record.id), missing)
        isempty(missing) && promote!(index, record.id)
    else
        push!(index.damaged, record.value)
        index.failures["block/" * record.value] = "Missing version value."
    end
    record
end

function scrub!(store::Store)
    previous, index = store.index[], Index()
    for id in diskids(store, "blocks")
        try
            readblock(store, id)
            index!(index, id)
        catch error
            error isa InterruptException && rethrow()
            push!(index.damaged, id)
            index.failures["block/" * id] = sprint(showerror, error)
        end
    end
    union!(index.registered, diskids(store, "versions"))
    if index.blocks != previous.blocks || index.registered != previous.registered
        for id in sort!(collect(index.registered))
            try
                record = Version(id, JSON.parse(String(readblock(store, id))))
                index!(index, store, record)
            catch error
                error isa InterruptException && rethrow()
                id ∉ index.blocks && push!(index.damaged, id)
                index.failures["version/" * id] = sprint(showerror, error)
            end
        end
        store.index[] = index
        notify(store.changed)
    else
        merge!(previous.failures, index.failures)
        union!(previous.damaged, index.damaged)
    end
    store
end

function validate(store::Store, record::Version)
    haskey(store, record.value) || throw(ArgumentError("Missing memory value $(record.value)."))
    for parent in record.parents
        parent in store.index[].registered || throw(ArgumentError("Missing memory parent $parent."))
        version(store, parent).key == record.key || throw(ArgumentError("Memory parents must refer to the same key."))
    end
    record
end

function ingest!(store::Store, id::AbstractString)
    record = validate(store, version(store, id))
    index = store.index[]
    if id ∉ index.registered
        dependencies(store, record)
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

function heads(store::Store, key::AbstractString)
    length(store.index[].records) == length(store.index[].registered) || throw(ArgumentError("Mesh has unreadable version metadata; repair before resolving heads."))
    heads(entries(store, key))
end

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
isready(store::Store, record::Version) = haskey(store, record.value) && all(in(store.index[].registered), record.parents)

function Base.merge!(store::Store, ids::AbstractVector{<:AbstractString})
    pending = setdiff(checkedhash.(ids), store.index[].registered)
    ready = filter(id -> haskey(store, id) && isready(store, version(store, id)), pending)
    for _ in Iterators.takewhile(_ -> !isempty(ready), Iterators.repeated(store))
        foreach(id -> ingest!(store, id), ready)
        setdiff!(pending, ready)
        ready = filter(id -> haskey(store, id) && isready(store, version(store, id)), pending)
    end
    sort!(pending)
end
