struct Plugin{F,D,T,M}
    role::Symbol
    create::F
    dependencies::D
    tools::T
    metadata::M
    isdefault::Bool
end

function Plugin(role::Symbol, create; dependencies=(), tools=(;), name=titlecase(replace(string(role), '_' => ' ')),
                description="Registered $role capability.", category="Extensions", isdefault=true)
    Plugin(role, create, dependencies, tools, (; name, description, category), isdefault)
end

pluginmetadata(::Nothing) = (;)
pluginmetadata(entry::Plugin) = entry.metadata
plugintools(entries) = merge((;), (entry.tools for entry in entries)...)
instantiateplugins(entries, options) = (; (entry.role => invokelatest(entry.create, options) for entry in entries)...)

struct PluginSource{O}
    path::String
    role::Symbol
    tools::Tuple{Vararg{Symbol}}
    options::O
end

function declarations(loader, cache, path)
    scope = Cordis.loadmodule!(loader, cache, path)
    invokelatest() do
        result = getfield(scope, Cordis.sourceresult)
        result isa Plugin ? (result,) : map(componententry, Tuple(componenttypes(scope)))
    end
end

function discoverplugins(loader, builtins, roots, base, options)
    entries = Dict{Symbol,Plugin}()
    sources = Dict{Symbol,PluginSource{typeof(options)}}()
    tools = Set(name for entry in builtins for name in keys(entry.tools))
    for root in roots, source in readdir(abspath(base, root); join=true)
        endswith(source, ".jl") && isfile(source) || continue
        path = realpath(source)
        discovered = declarations(loader, loader.cache, path)
        isempty(discovered) && throw(ArgumentError("$path must declare a Component or return a Plugin."))
        for entry in discovered
            (haskey(builtins, entry.role) || haskey(entries, entry.role)) && throw(ArgumentError("Duplicate plugin role $(entry.role) in $path."))
            duplicate = intersect(tools, keys(entry.tools))
            isempty(duplicate) || throw(ArgumentError("Duplicate tools in $path: $(join(sort!(collect(duplicate)), ", "))."))
            union!(tools, keys(entry.tools))
            entries[entry.role] = entry
            sources[entry.role] = PluginSource(path, entry.role, keys(entry.tools), options)
        end
    end
    roles = Tuple(sort!(collect(keys(entries))))
    NamedTuple{roles}(map(name -> entries[name], roles)), NamedTuple{roles}(map(name -> sources[name], roles))
end

function declaration(loader, cache, source)
    definitions = declarations(loader, cache, source.path)
    entry = only(entry for entry in definitions if entry.role === source.role)
    keys(entry.tools) == source.tools || throw(ArgumentError("Changing tool names in $(source.path) requires a new profile."))
    entry
end

function Cordis.entrycomponent(loader, cache, path::String, source::PluginSource)
    entry = declaration(loader, cache, source)
    function activate(context)
        callback = invokelatest(entry.create, (; source.options..., context))
        Cordis.provide(entry.role, callback)(context)
    end
    Cordis.Component(; entry.dependencies, provisions=(entry.role,), effects=(activate,))
end

function Cordis.entrycomponent(loader, cache, path::String, (name, source)::Pair{Symbol,<:PluginSource})
    entry = declaration(loader, cache, source)
    toolentry(name, entry.tools[name], (; entry.role => entry)).config
end

requireplugins(plugins::NamedTuple, required) = requireplugins(keys(plugins), required)
function requireplugins(plugins, required)
    missing = setdiff(required, plugins)
    isempty(missing) || throw(ArgumentError("Missing plugin roles: $(join(missing, ", "))."))
    plugins
end
