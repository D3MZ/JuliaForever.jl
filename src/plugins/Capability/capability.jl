abstract type Arguments end

struct ParallelTools end
struct SequentialTools end

struct UnknownCapability
    name::Symbol
end

struct Capability{I,F,E}
    name::Symbol
    description::String
    operation::Symbol
    callback::F
    owner::Symbol
    execution::E
end

function Capability(owner::Symbol, name::Symbol, description, ::Type{I}; operation=name, execution=SequentialTools()) where {I<:Arguments}
    Capability{I,Symbol,typeof(execution)}(name, description, operation, owner, owner, execution)
end

function Capability(capability::Capability{I}, callback; description=capability.description) where I
    Capability{I,typeof(callback),typeof(capability.execution)}(capability.name, description, capability.operation, callback, capability.owner, capability.execution)
end

schema(::Type{String}) = (type="string",)
schema(::Type{T}) where {T<:Integer} = (type="integer",)
schema(::Type{Bool}) = (type="boolean",)
schema(::Type{T}) where {T<:AbstractFloat} = (type="number",)
schema(::Type{Vector{T}}) where T = (type="array", items=schema(T))
schema(::Type{Nothing}) = (type="null",)
schema(::Type{Union{Nothing,T}}) where T = (anyOf=(schema(T), schema(Nothing)),)
schema(::Type{T}) where {T<:Arguments} = schema(T, filter(name -> !(Nothing <: fieldtype(T, name)), fieldnames(T)))

function schema(::Type{T}, required=fieldnames(T)) where T
    names = fieldnames(T)
    properties = NamedTuple{names}(map(schema, fieldtypes(T)))
    (; type="object", properties, required=String[string(name) for name in required], additionalProperties=false)
end

schema(capability::Capability{I}) where I = (name=capability.name, description=capability.description, parameters=schema(I))
execution(capability::Capability) = capability.execution
capabilities(tools::Capability...) = NamedTuple{map(tool -> tool.name, tools)}(tools)

decode(::Type{String}, value::AbstractString) = String(value)
decode(::Type{Bool}, value::Bool) = value
decode(::Type{Nothing}, ::Nothing) = nothing
decode(::Type{Nothing}, value) = convert(Nothing, value)
decode(::Type{Nothing}, value::NamedTuple) = convert(Nothing, value)
decode(::Type{T}, value::Union{Signed,Unsigned,AbstractFloat}) where {T<:Union{Signed,Unsigned,AbstractFloat}} = convert(T, value)
decode(::Type{T}, value::T) where {T<:Arguments} = value
decode(::Type{Vector{T}}, values::Union{Tuple,AbstractVector}) where T = T[decode(T, value) for value in values]
decode(::Type{Union{Nothing,T}}, value) where T = decode(T, value)
decode(::Type{Union{Nothing,T}}, ::Nothing) where T = nothing
decode(::Type{Union{Nothing,T}}, value::NamedTuple) where T = decode(T, value)
decode(::Type{T}, value::NamedTuple) where {T<:Union{Integer,AbstractFloat,AbstractString}} = convert(T, value)
decode(::Type{T}, value::NamedTuple) where {T<:Arguments} = parse(T, value)
decode(::Type{T}, value::NamedTuple) where T = decode(T, value, fieldnames(T))
decode(::Type{T}, value::NamedTuple{Names,<:NTuple{N,Any}}, names::NTuple{N,Symbol}) where {T,Names,N} = T(map(name -> decode(fieldtype(T, name), value[name]), names)...)
decode(::Type{T}, value::NamedTuple{Names,<:NTuple{N,Any}}, names::NTuple{N,Symbol}) where {T<:NamedTuple,Names,N} = T(map(name -> decode(fieldtype(T, name), value[name]), names))

function Base.parse(::Type{T}, values::NamedTuple) where {T<:Arguments}
    T(; (name => decode(fieldtype(T, name), value) for (name, value) in pairs(values))...)
end

function Base.parse(capability::Capability{I}, arguments::NamedTuple) where I
    Invocation{capability.owner}(capability.operation, parse(I, arguments), capability.callback)
end

Base.pairs(arguments::Arguments) = (name => getfield(arguments, name) for name in fieldnames(typeof(arguments)))

struct NoArguments <: Arguments end

@kwdef struct NamedTask <: Arguments
    name::String
end

@kwdef struct Prompt <: Arguments
    prompt::String
end
