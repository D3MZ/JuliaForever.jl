struct PluginRegistry
    runtime::Cordis.Runtime
    snapshot::Base.Lockable{Base.RefValue{NamedTuple},ReentrantLock}
end

function PluginRegistry(plugins::NamedTuple=(;))
    registry = PluginRegistry(Cordis.Runtime(), Base.Lockable(Ref{NamedTuple}((; plugins=(;), disabled=(;), generation=0))))
    updateplugins!(registry, plugins)
    registry
end

registrystate(registry::PluginRegistry) = lock(getindex, registry.snapshot)
function pluginprofile(registry::PluginRegistry)
    (; plugins, generation) = registrystate(registry)
    (; plugins, generation)
end

function pluginvalues(registry::PluginRegistry, names::Tuple)
    plugins = pluginprofile(registry).plugins
    NamedTuple{names}(map(name -> plugins[name], names))
end

Base.@nospecializeinfer function reconcileplugins!(@nospecialize(configure), registry::PluginRegistry)
    lock(registry.snapshot) do state
        desired = configure(state[].plugins)
        disabled = (; (name => entry for (name, entry) in pairs(state[].disabled) if haskey(desired, name) && desired[name] === entry.fallback)...)
        publishplugins!(registry.runtime, state, desired, disabled)
    end
end

Base.@nospecializeinfer function publishplugins!(runtime, state, @nospecialize(desired), @nospecialize(disabled))
    profile = state[]
    context = Cordis.Context(runtime)
    (; removed, added) = Cordis.reconcile!(context, profile.plugins, desired; same=(===)) do name, callback
        Cordis.Component(; provisions=(name,), effects=(Cordis.provide(name, callback),))
    end
    isempty(removed) && isempty(added) && disabled === profile.disabled && return profile

    names = Tuple(name for name in union(keys(profile.plugins), keys(desired)) if haskey(desired, name))
    plugins = NamedTuple{names}(map(name -> Cordis.lookup(context, name), names))
    state[] = (; plugins, disabled, generation=profile.generation + 1)
end

Base.@nospecializeinfer function updateplugins!(registry::PluginRegistry, @nospecialize(additions::NamedTuple=(;)); remove=())
    profile = reconcileplugins!(registry) do old
        merge(withoutroles(old, remove), additions)
    end
    (; profile.plugins, profile.generation)
end

function setplugin!(registry::PluginRegistry, name::Symbol, enabled::Bool, aliases)
    lock(registry.snapshot) do state
        (; plugins, disabled) = state[]
        callback = plugins[name]
        enabled == !haskey(disabled, name) && return state[]
        if enabled
            publishplugins!(registry.runtime, state, merge(plugins, (; name => disabled[name].saved)), withoutroles(disabled, (name,)))
        else
            fallback = disabledcallback(Val(name))
            entry = (; saved=callback, fallback, aliases)
            publishplugins!(registry.runtime, state, merge(plugins, (; name => fallback)), merge(disabled, (; name => entry)))
        end
    end
end

function agentprofile(agent, plugins=agent.plugins, disabled=(;))
    aliases = Iterators.flatten(entry.aliases for entry in values(disabled))
    configured = agent.settings.tools
    eligible((name, tool)) = name ∉ aliases && toolenabled(tool.owner, plugins, disabled)
    tools = all(eligible, pairs(configured)) ? configured : (; (pair for pair in pairs(configured) if eligible(pair))...)
    plugins === agent.plugins && tools === configured ? agent : AgentSpec(plugins, merge(agent.settings, (; tools)))
end

toolenabled(::Nothing, plugins, disabled) = true
toolenabled(owner::Symbol, plugins, disabled) = haskey(plugins, owner) && !haskey(disabled, owner)
