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
            Core.declare_const(scope, PLUGINS, entries)
            entries
        end
    end
end

function discoverplugins(loader, roots, base, options)
    sources = PluginSource{typeof(options)}[]
    isplugin(path) = endswith(path, ".jl") && isfile(path)
    for root in roots, source in Iterators.filter(isplugin, readdir(abspath(base, root); join=true))
        path = realpath(source)
        for (role, entry) in pairs(declarations(loader, loader.cache, path))
            push!(sources, PluginSource(path, role, keys(entry.tools), options))
        end
    end
    entries = Tuple(sort!(sources; by=source -> source.role))
    NamedTuple{map(source -> source.role, entries)}(entries)
end

declaration(loader, cache, source) = declarations(loader, cache, source.path)[source.role]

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
