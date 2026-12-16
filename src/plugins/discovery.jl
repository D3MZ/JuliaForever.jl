abstract type Component end

component(type::Type{<:Component}, options) = type()
(plugin::Component)(arguments...; options...) = implementation(plugin)(arguments...; options...)

componentname(type) = Symbol(lowercase(string(nameof(type))))
componentdefault(type) = true
componenttools(type) = (;)
dependencies(type) = ()
componentcategory(type) = isempty(componenttools(type)) ? "Core" : "Tools"
componenttitle(type) = titlecase(replace(string(componentname(type)), '_' => ' '))
componententry(type) = Plugin(componentname(type), options -> component(type, options); dependencies=dependencies(type), tools=componenttools(type), name=componenttitle(type), description="", category=componentcategory(type), isdefault=componentdefault(type))

function declarations(scope::Module)
    types = unique(value for name in names(scope; all=true) if isdefined(scope, name) for value in (getfield(scope, name),)
        if value isa Union{DataType,UnionAll} && !isabstracttype(value) && hasmethod(component, Tuple{Type{value},NamedTuple}))
    ordered = sort!(collect(types); by=componentname)
    roles = Tuple(componentname.(ordered))
    length(unique(roles)) == length(roles) || throw(ArgumentError("Each component must provide a distinct role."))
    NamedTuple{roles}(Tuple(componententry(type) for type in ordered))
end

const LOADEDSOURCES = Set([@__FILE__, joinpath(@__DIR__, "load.jl")])

function loadplugin(path)
    source = abspath(joinpath(@__DIR__, path))
    push!(LOADEDSOURCES, source)
    include(source)
    source
end

function loadcomponents(directory)
    include_dependency(directory)
    sources = (isdir(path) ? joinpath(path, lowercase(basename(path)) * ".jl") : path for path in readdir(directory; join=true))
    Tuple(loadplugin(path) for path in sources if endswith(path, ".jl") && isfile(path) && path ∉ LOADEDSOURCES)
end
