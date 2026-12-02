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

Base.@nospecializeinfer function updateplugins!(registry::PluginRegistry, @nospecialize(additions::NamedTuple=(;)); remove=())
    lock(registry.snapshot) do state
        profile = state[]
        old = profile.plugins
        retired = filter(keys(old)) do name
            haskey(additions, name) ? old[name] !== additions[name] : name in remove
        end
        inserted = filter(name -> !haskey(old, name) || name in retired, keys(additions))
        isempty(retired) && isempty(inserted) && return profile

        runtime = registry.runtime
        foreach(name -> Cordis.retire!(runtime, name), retired)
        isempty(retired) || Cordis.settle!(runtime)
        context = Cordis.Context(runtime)
        for name in inserted
            effect = Cordis.provide(name, additions[name])
            component = Cordis.Component(; provisions=(name,), effects=(effect,))
            Cordis.insert!(context, component; id=name)
        end
        isempty(inserted) || Cordis.settle!(runtime)

        kept = filter(name -> !(name in retired) || haskey(additions, name), keys(old))
        appended = filter(name -> !haskey(old, name), keys(additions))
        names = (kept..., appended...)
        plugins = NamedTuple{names}(map(name -> Cordis.lookup(context, name), names))
        state[] = (; plugins, generation=profile.generation + 1)
    end
end
