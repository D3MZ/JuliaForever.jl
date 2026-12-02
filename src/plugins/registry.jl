struct PluginRegistry
    runtime::Cordis.Runtime
    snapshot::Base.Lockable{Base.RefValue{NamedTuple},ReentrantLock}
end

function PluginRegistry(plugins::NamedTuple=(;))
    registry = PluginRegistry(Cordis.Runtime(), Base.Lockable(Ref{NamedTuple}((; plugins=(;), generation=0))))
    updateplugins!(registry, plugins)
    registry
end

pluginprofile(registry::PluginRegistry) = lock(getindex, registry.snapshot)
function pluginvalues(registry::PluginRegistry, names::Tuple)
    plugins = pluginprofile(registry).plugins
    NamedTuple{names}(map(name -> plugins[name], names))
end

Base.@nospecializeinfer function reconcileplugins!(@nospecialize(configure), registry::PluginRegistry)
    lock(registry.snapshot) do state
        profile = state[]
        desired = configure(profile.plugins)
        context = Cordis.Context(registry.runtime)
        (; removed, added) = Cordis.reconcile!(context, profile.plugins, desired; same=(===)) do name, callback
            Cordis.Component(; provisions=(name,), effects=(Cordis.provide(name, callback),))
        end
        isempty(removed) && isempty(added) && return profile

        names = Tuple(name for name in union(keys(profile.plugins), keys(desired)) if haskey(desired, name))
        plugins = NamedTuple{names}(map(name -> Cordis.lookup(context, name), names))
        state[] = (; plugins, generation=profile.generation + 1)
    end
end

Base.@nospecializeinfer function updateplugins!(registry::PluginRegistry, @nospecialize(additions::NamedTuple=(;)); remove=())
    reconcileplugins!(registry) do old
        isempty(remove) && return merge(old, additions)
        kept = (; (name => callback for (name, callback) in pairs(old) if name ∉ remove)...)
        merge(kept, additions)
    end
end
