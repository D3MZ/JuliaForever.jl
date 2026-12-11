struct Store
    directory::String
    function Store(directory::AbstractString)
        root = abspath(directory)
        foreach(path -> mkpath(path; mode=0o700), (root, joinpath(root, "blocks"), joinpath(root, "versions")))
        foreach(path -> syncdirectory(path, Val(Sys.iswindows())), (root, dirname(root)))
        new(root)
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

function durablemove(source, destination, ::Val{true})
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
Base.haskey(store::Store, id::AbstractString) = isfile(blockpath(store, id))

function Base.put!(store::Store, bytes::Vector{UInt8})
    id = digest(bytes)
    persist(blockpath(store, id), bytes)
    id
end

function Base.put!(store::Store, id::AbstractString, bytes::Vector{UInt8})
    checkedhash(id) == digest(bytes) || throw(ArgumentError("Block digest mismatch."))
    put!(store, bytes)
end

function Base.read(store::Store, id::AbstractString)
    bytes = read(blockpath(store, id))
    digest(bytes) == id || throw(ArgumentError("Corrupt mesh block $id."))
    bytes
end

blocks(store::Store) = sort!(filter(ishash, readdir(joinpath(store.directory, "blocks"))))
versions(store::Store) = sort!(filter(ishash, readdir(joinpath(store.directory, "versions"))))

struct Version
    id::String
    key::String
    value::String
    parents::Vector{String}
    author::String
    deleted::Bool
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

version(store::Store, id::AbstractString) = Version(id, JSON.parse(String(read(store, id))))

function validate(store::Store, record::Version)
    read(store, record.value)
    for parent in record.parents
        isfile(versionpath(store, parent)) || throw(ArgumentError("Missing memory parent $parent."))
        version(store, parent).key == record.key || throw(ArgumentError("Memory parents must refer to the same key."))
    end
    record
end

function ingest!(store::Store, id::AbstractString)
    record = validate(store, version(store, id))
    persist(versionpath(store, id), UInt8[])
    record
end

function commit!(store::Store, key::AbstractString, bytes::Vector{UInt8}; parents=[entry.id for entry in heads(store, key)], author::AbstractString, deleted::Bool=false)
    value = put!(store, bytes)
    payload = canonical((; kind="memory", schema=1, key=String(key), value, parents=sort!(unique(String.(parents))), author=String(author), deleted))
    ingest!(store, put!(store, collect(codeunits(payload))))
end

function heads(store::Store, key::AbstractString)
    records = filter(record -> record.key == key, version.(Ref(store), versions(store)))
    superseded = Set(parent for record in records for parent in record.parents)
    filter(record -> record.id ∉ superseded, records)
end

struct MemoryValue
    version::Version
    bytes::Vector{UInt8}
end

readmemory(store::Store, key::AbstractString) = [MemoryValue(record, read(store, record.value)) for record in heads(store, key)]

function Base.keys(store::Store)
    sort!(unique(record.key for record in version.(Ref(store), versions(store))))
end

function isready(store::Store, record::Version)
    haskey(store, record.value) && all(parent -> isfile(versionpath(store, parent)), record.parents)
end

function Base.merge!(store::Store, ids::AbstractVector{<:AbstractString})
    pending = setdiff(checkedhash.(ids), versions(store))
    ready = filter(id -> haskey(store, id) && isready(store, version(store, id)), pending)
    for _ in Iterators.takewhile(_ -> !isempty(ready), Iterators.repeated(store))
        foreach(id -> ingest!(store, id), ready)
        setdiff!(pending, ready)
        ready = filter(id -> haskey(store, id) && isready(store, version(store, id)), pending)
    end
    sort!(pending)
end
