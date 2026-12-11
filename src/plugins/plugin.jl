struct Plugin{F,T,M}
    role::Symbol
    create::F
    tools::T
    metadata::M
    isdefault::Bool
end

function Plugin(role::Symbol, create; tools=(;), name=titlecase(replace(string(role), '_' => ' ')),
                description="Registered $role capability.", category="Extensions", isdefault=true)
    owned = map(tool -> ToolSpec(tool.name, tool.description, tool.parameters, tool.plan, role), tools)
    Plugin(role, create, owned, (; name, description, category), isdefault)
end

pluginmetadata(::Nothing) = (;)
pluginmetadata(entry::Plugin) = entry.metadata
ownedtools(::Nothing) = ()
ownedtools(entry::Plugin) = keys(entry.tools)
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

struct DisabledCapability
    name::Symbol
end

(capability::DisabledCapability)(arguments...; options...) = (; unavailable=true, component=string(capability.name), message="$(capability.name) disabled for this run.")
disabledcallback(::Val{Name}) where Name = DisabledCapability(Name)

function requireplugins(plugins, required)
    missing = filter(name -> !haskey(plugins, name), required)
    isempty(missing) || throw(ArgumentError("Missing plugin roles: $(join(missing, ", "))."))
    plugins
end

withoutroles(values, ::Tuple{}) = values
withoutroles(values, names) = (; (name => value for (name, value) in pairs(values) if name ∉ names)...)
