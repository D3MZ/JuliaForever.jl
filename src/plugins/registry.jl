const PluginRegistry = Mailbox{@NamedTuple{runtime::Cordis.Runtime, profile::Base.RefValue{NamedTuple}}}

function PluginRegistry(plugins::NamedTuple=(;))
    registry = Mailbox((; runtime=Cordis.Runtime(), profile=Ref{NamedTuple}((; plugins=(;), disabled=(;), generation=0))))
    updateplugins!(registry, plugins)
    registry
end

registrystate(registry::PluginRegistry) = request(state -> state.profile[], registry)
pluginprofile(registry::PluginRegistry) = NamedTuple{(:plugins, :generation)}(registrystate(registry))
pluginvalues(registry::PluginRegistry, names::Tuple) = NamedTuple{names}(pluginprofile(registry).plugins)

Base.@nospecializeinfer function reconcileplugins!(@nospecialize(configure), registry::PluginRegistry)
    request(registry) do state
        profile = state.profile[]
        desired = configure(profile.plugins)
        disabled = (; (name => entry for (name, entry) in pairs(profile.disabled) if haskey(desired, name) && desired[name] === entry.fallback)...)
        publishplugins!(state.runtime, state.profile, desired, disabled)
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
    plugins = NamedTuple{names}(desired)
    state[] = (; plugins, disabled, generation=profile.generation + 1)
end

Base.@nospecializeinfer function updateplugins!(registry::PluginRegistry, @nospecialize(additions::NamedTuple=(;)); remove=())
    profile = reconcileplugins!(registry) do old
        merge(withoutroles(old, remove), additions)
    end
    (; profile.plugins, profile.generation)
end

function setplugin!(registry::PluginRegistry, name::Symbol, enabled::Bool, aliases)
    request(registry) do state
        (; plugins, disabled) = state.profile[]
        callback = plugins[name]
        enabled == !haskey(disabled, name) && return state.profile[]
        fallback = enabled ? disabled[name].saved : disabledcallback(Val(name))
        entries = enabled ? withoutroles(disabled, (name,)) : merge(disabled, (; name => (; saved=callback, fallback, aliases)))
        publishplugins!(state.runtime, state.profile, merge(plugins, (; name => fallback)), entries)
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
