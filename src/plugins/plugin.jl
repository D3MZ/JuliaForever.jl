struct Plugin{F,D,T,M}
    role::Symbol
    create::F
    dependencies::D
    tools::T
    metadata::M
    isdefault::Bool
end

pluginmetadata(role; name=titlecase(replace(string(role), '_' => ' ')), description="Registered $role capability.", category="Extensions") = (; name, description, category)
Plugin(role::Symbol, create; dependencies=(), tools=(;), isdefault=true, metadata...) = Plugin(role, create, dependencies, tools, pluginmetadata(role; metadata...), isdefault)

plugintools(entries) = merge((;), (entry.tools for entry in entries)...)
instantiateplugins(entries, options) = (; (entry.role => invokelatest(entry.create, options) for entry in entries)...)

struct PluginSource{O}
    path::String
    role::Symbol
    tools::Tuple{Vararg{Symbol}}
    options::O
end

const PLUGINS = gensym(:plugins)

function declarations(loader, cache, path)
    scope = Cordis.loadmodule!(loader, cache, path)
    invokelatest() do
        if isdefined(scope, PLUGINS)
            getfield(scope, PLUGINS)
        else
            result = getfield(scope, Cordis.sourceresult)
            entries = result isa Plugin ? (; result.role => result) : declarations(scope)
            isempty(entries) && throw(ArgumentError("$path must declare a Component or return a Plugin."))
            Core.declare_const(scope, PLUGINS, entries)
            entries
        end
    end
end

function discoverplugins(loader, roots, base, options)
    sources = Dict{Symbol,PluginSource{typeof(options)}}()
    tools = Set(name for entry in BUILTINENTRIES for name in keys(entry.tools))
    for root in roots, source in readdir(abspath(base, root); join=true)
        endswith(source, ".jl") && isfile(source) || continue
        path = realpath(source)
        for (role, entry) in pairs(declarations(loader, loader.cache, path))
            (haskey(BUILTINENTRIES, role) || haskey(sources, role)) && throw(ArgumentError("Duplicate plugin role $role in $path."))
            duplicate = intersect(tools, keys(entry.tools))
            isempty(duplicate) || throw(ArgumentError("Duplicate tools in $path: $(join(sort!(collect(duplicate)), ", "))."))
            union!(tools, keys(entry.tools))
            sources[role] = PluginSource(path, role, keys(entry.tools), options)
        end
    end
    (; (role => sources[role] for role in sort!(collect(keys(sources))))...)
end

function declaration(loader, cache, source)
    entry = declarations(loader, cache, source.path)[source.role]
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
