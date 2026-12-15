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

function discoverplugins(builtins, roots, base)
    entries = Dict{Symbol,Plugin}()
    tools = Set(name for entry in builtins for name in keys(entry.tools))
    for root in roots, path in readdir(abspath(base, root); join=true)
        endswith(path, ".jl") && isfile(path) || continue
        scope = Module(gensym(:JuliaForeverPlugin))
        result = Base.include(scope, path)
        discovered = result isa Plugin ? (result,) : invokelatest(() -> map(componententry, Tuple(componenttypes(scope))))
        isempty(discovered) && throw(ArgumentError("$path must declare a Component or return a Plugin."))
        for entry in discovered
            (haskey(builtins, entry.role) || haskey(entries, entry.role)) && throw(ArgumentError("Duplicate plugin role $(entry.role) in $path."))
            duplicate = intersect(tools, keys(entry.tools))
            isempty(duplicate) || throw(ArgumentError("Duplicate tools in $path: $(join(sort!(collect(duplicate)), ", "))."))
            union!(tools, keys(entry.tools))
            entries[entry.role] = entry
        end
    end
    (; (name => entries[name] for name in sort!(collect(keys(entries))))...)
end

requireplugins(plugins::NamedTuple, required) = requireplugins(keys(plugins), required)
function requireplugins(plugins, required)
    missing = setdiff(required, plugins)
    isempty(missing) || throw(ArgumentError("Missing plugin roles: $(join(missing, ", "))."))
    plugins
end
