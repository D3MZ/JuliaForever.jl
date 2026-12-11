using SHA: sha256, bytes2hex
using Serialization: serialize, deserialize

abstract type Objects end

struct Object{T}
    digest::NTuple{32,UInt8}
    bytes::Int
end

struct ObjectStore <: Objects
    directory::String
    ObjectStore(directory) = new(abspath(mkpath(directory)))
end

struct MemoryObjects <: Objects
    values::Lockable{Dict{NTuple{32,UInt8},Vector{UInt8}},ReentrantLock}
end

MemoryObjects() = MemoryObjects(Lockable(Dict{NTuple{32,UInt8},Vector{UInt8}}()))

struct ObjectCorruption <: Exception
    digest::NTuple{32,UInt8}
end

struct ObjectSerialization <: Exception
    type::String
end

Base.showerror(io::IO, error::ObjectCorruption) = print(io, "Object integrity check failed: ", bytes2hex(error.digest))
Base.showerror(io::IO, error::ObjectSerialization) = print(io, "Cannot persist ", error.type, "; return durable data instead of a live runtime value.")
Base.string(object::Object) = bytes2hex(object.digest)
Base.show(io::IO, object::Object{T}) where T = print(io, "Object{", T, "}(\"", string(object), "\", ", object.bytes, " bytes)")

Base.write(objects::Objects, value::Union{Function,Module,Task,IO}) = throw(ObjectSerialization(string(typeof(value))))

function Base.write(objects::Objects, value::T) where T
    buffer = IOBuffer()
    serialize(buffer, value)
    bytes = take!(buffer)
    object = Object{T}(Tuple(sha256(bytes)), length(bytes))
    write(objects, object.digest, bytes)
    object
end

function Base.write(objects::ObjectStore, digest::NTuple{32,UInt8}, bytes::Vector{UInt8})
    path = joinpath(objects.directory, bytes2hex(digest))
    mktemp(objects.directory) do temporary, stream
        write(stream, bytes)
        close(stream)
        Base.Filesystem.rename(temporary, path)
    end
    length(bytes)
end

function Base.write(objects::MemoryObjects, digest::NTuple{32,UInt8}, bytes::Vector{UInt8})
    lock(objects.values) do values
        values[digest] = copy(bytes)
    end
    length(bytes)
end

Base.read(objects::ObjectStore, digest::NTuple{32,UInt8}) = read(joinpath(objects.directory, bytes2hex(digest)))
Base.read(objects::MemoryObjects, digest::NTuple{32,UInt8}) = lock(values -> copy(values[digest]), objects.values)

Base.read(objects::Objects, object::Object) = read(object, read(objects, object.digest))

function Base.read(objects::Objects, reference::AbstractString)
    digest = Tuple(hex2bytes(reference))::NTuple{32,UInt8}
    bytes = read(objects, digest)
    read(Object{Any}(digest, length(bytes)), bytes)
end

function Base.read(object::Object{T}, bytes::Vector{UInt8}) where T
    object.bytes == length(bytes) && object.digest == Tuple(sha256(bytes)) || throw(ObjectCorruption(object.digest))
    deserialize(IOBuffer(bytes))::T
end
