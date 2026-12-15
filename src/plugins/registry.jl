struct PluginRegistry{L}
    runtime::Cordis.Runtime
    loader::L
    snapshot::Lockable{RefValue{NamedTuple},ReentrantLock}
end

function PluginRegistry(plugins::NamedTuple=(;))
    loader = Cordis.Loader(Dict{String,Tuple}())
    profile = (; plugins=(;), generation=loader.generation)
    state = (; profile, roles=(), tools=(;), host=nothing)
    registry = PluginRegistry(loader.runtime, loader, Lockable(Ref{NamedTuple}(state)))
    isempty(plugins) || updateplugins!(registry, plugins)
    registry
end

pluginprofile(registry) = lock(state -> state[].profile, registry.snapshot)
pluginvalues(registry::PluginRegistry, names::Tuple) = pluginprofile(registry).plugins[names]

project(plugin, metadata) = plugin
function provision(name, callback, dependencies=(); disabled=false)
    effect = Cordis.provide(name, callback; ψ=project)
    Cordis.Entry(name, nothing, Cordis.Component(; dependencies, provisions=(name,), effects=(effect,)); disabled)
end

dependencies(entry::Plugin) = entry.dependencies
pluginentry(name, callback, entries; disabled=false) = provision(name, callback, dependencies(get(entries, name, nothing)); disabled)
pluginentry(name, source::PluginSource, entries; disabled=false) = Cordis.Entry(name, source.path, source; disabled)
componententries(::Nothing) = BUILTINENTRIES
componententries(settings) = merge(BUILTINENTRIES, get(settings, :pluginentries, (;)))
toolid(name) = Symbol("#tool:", name)
dependencies(tool::Capability) = (tool.owner,)

toolnames(entry::Plugin) = keys(entry.tools)
toolnames(info) = get(info, :tools, ())
function toolentry(name, tool, metadata=(;))
    aliases = (role for (role, info) in pairs(metadata) if name in toolnames(info))
    provision(toolid(name), tool, Tuple(union(dependencies(tool), aliases)))
end

function toolentry(name, tool, metadata, plugins)
    owner = get(plugins, tool.owner, nothing)
    owner isa PluginSource && name in owner.tools ? Cordis.Entry(toolid(name), owner.path, name => owner) : toolentry(name, tool, metadata)
end

function bindings(context, names, key=identity)
    (; (name => Cordis.lookup(context, key(name)) for name in names if haskey(context, key(name)))...)
end

@nospecializeinfer function publish!(registry, state, @nospecialize(plan), @nospecialize(agent))
    context = Cordis.Context(registry.runtime)
    plugins = bindings(context, plan.roles)
    profile = (; plugins, generation=registry.loader.generation)
    tools = bindings(context, keys(plan.tools), toolid)
    snapshot = snapshot!(plan.host, agent, plugins, tools)
    state[] = merge(plan, (; profile))
    snapshot
end

snapshot!(::Nothing, ::Nothing, plugins, tools) = nothing
snapshot!(::Nothing, settings, plugins, tools) = Agent(plugins, merge(settings, (; tools)))

@nospecializeinfer function reconcileplugins!(registry, state, @nospecialize(entries), @nospecialize(plan), @nospecialize(agent)=nothing)
    Cordis.reconcile!(registry.loader, entries)
    if agent !== nothing || registry.loader.generation != state[].profile.generation
        publish!(registry, state, plan, agent)
    end
end

@nospecializeinfer function updateplugins!(registry::PluginRegistry, @nospecialize(additions::NamedTuple=(;)); remove=())
    lock(registry.snapshot) do state
        plan = state[]
        roles = Tuple(union(setdiff(plan.roles, remove), keys(additions)))
        requireplugins(roles, dependencies(typeof(plan.host)))
        entries = copy(registry.loader.entries)
        foreach(name -> delete!(entries, name), remove)
        for (name, callback) in pairs(additions)
            entries[name] = pluginentry(name, callback, componententries(plan.host))
        end
        reconcileplugins!(registry, state, values(entries), merge(plan, (; roles)))
        state[].profile
    end
end

unregistered(::Nothing, agent) = agent.plugins
unregistered(registry, agent) = isempty(registry.loader.entries) ? agent.plugins : (;)

configuration(::Nothing, host) = ((), (;), Dict{Symbol,NamedTuple}())
function configuration(registry::PluginRegistry, host)
    lock(registry.snapshot) do state
        isnothing(state[].host) || state[].host === host || throw(ArgumentError("Plugin registry already belongs to a host."))
        state[].roles, state[].tools, copy(registry.loader.entries)
    end
end

function configure!(registry, plugins, settings; host=nothing, agent=merge(settings, (; pluginregistry=registry)), source=registry)
    roles, tools, entries = configuration(source, host)
    selection = get(settings, :plugins, (;))
    disabled = map(Symbol, get(selection, :disabled, ()))
    definitions = componententries(settings)
    roles = Tuple(union(roles, keys(plugins)))
    requireplugins(setdiff(roles, disabled), dependencies(Host))
    for (name, callback) in pairs(plugins)
        entries[name] = pluginentry(name, callback, definitions; disabled=name in disabled)
    end
    tools = merge(tools, settings.tools)
    if host !== nothing
        tools = merge(tools, plugintools(map(name -> definitions[name], CHAT_ROLES)))
        timer = timerentry(host, settings.automations)
        entries[timer.id] = timer
    end
    for (name, tool) in pairs(tools)
        haskey(entries, toolid(name)) || (entries[toolid(name)] = toolentry(name, tool, definitions, plugins))
    end
    lock(registry.snapshot) do state
        reconcileplugins!(registry, state, values(entries), (; host, roles, tools), agent)
    end
end

Cordis.reload!(registry::PluginRegistry, path::AbstractString) = Cordis.reload!(registry, (path,))
function Cordis.reload!(registry::PluginRegistry, paths)
    lock(registry.snapshot) do state
        try
            Cordis.reload!(registry.loader, Set(realpath(path) for path in paths))
        finally
            publish!(registry, state, state[], nothing)
        end
    end
end

function setplugin!(registry, name, enabled)
    lock(registry.snapshot) do state
        entries = registry.loader.entries
        name in state[].roles || throw(KeyError(name))
        replacement = merge(entries[name], (; disabled=!enabled))
        desired = (entry.id === name ? replacement : entry for entry in values(entries))
        reconcileplugins!(registry, state, desired, state[])
    end
end
