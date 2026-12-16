function baseplugins(; root=pwd(), directory=joinpath(root, ".juliaforever"))
    instantiateplugins(DEFAULTENTRIES, (; root, directory))
end

function terminalactivityprofile(style=Symbol(DEFAULTS.terminal.activity_style))
    activitygrouped(style)
    terminal = (args...; options...) -> launchterminal(args...; activity_style=style, options...)
    (; terminal)
end

openaiprofile(; subscription=false) = (model=(protocol=subscription ? :chatgpt : :openai,),)

openrouterprofile() = (model=(protocol=:openrouter,),)

codexprofile(; inference=true) = merge(inference ? (model=(protocol=:codex,),) : (;), (codex=(enabled=true,),))

codexmode(settings) = get(get(settings, :codex, (;)), :enabled, DEFAULTS.codex.enabled)
codexenabled(settings) = codexenabled(settings, codexmode(settings))
codexenabled(settings, enabled::Bool) = enabled
codexenabled(settings, mode::AbstractString) = codexenabled(settings, Val(Symbol(mode)))
codexenabled(settings, ::Val{:auto}) = Val(settings.model.protocol) isa Codex || Sys.which("codex") !== nothing

function composeagent(plugins, values; env=ENV, root=pwd(), directory=joinpath(root, ".juliaforever"), pluginbase=root, registry=PluginRegistry())
    selection = get(values, :plugins, (;))
    sources = discoverplugins(registry.loader, get(selection, :roots, ()), pluginbase, (; root, directory, env))
    entries = map(source -> declaration(registry.loader, registry.loader.cache, source), sources)
    settings = resolvesettings(values)
    plugins = merge(sources, plugins)
    if codexenabled(settings)
        mediadirectory = plugins.journal isa Journal ? plugins.journal.directory : directory
        options = (; directory=mediadirectory, env, root, codex=true, voice=get(settings, :live_voice, DEFAULTS.live_voice))
        plugins = merge(instantiateplugins((BUILTINENTRIES.image_generation, BUILTINENTRIES.dictation, BUILTINENTRIES.live_voice), options), plugins)
        settings = merge(settings, (; tools=merge(BUILTINENTRIES.image_generation.tools, settings.tools)))
    elseif !isempty(get(env, credentialname(Val(:openai)), ""))
        plugins = merge(instantiateplugins((BUILTINENTRIES.live_voice,), (; env, voice=get(settings, :live_voice, DEFAULTS.live_voice))), plugins)
    end
    agent = Agent(; plugins, settings, registry, env, entries)
    meshagent!(registry, agent, root, directory)
end

function environmentsettings(env)
    model = (; (name => env[variable] for (name, variable) in (:protocol => "JULIAFOREVER_PROTOCOL", :model => "JULIAFOREVER_MODEL", :endpoint => "JULIAFOREVER_ENDPOINT", :thinking => "JULIAFOREVER_THINKING") if haskey(env, variable))...)
    authentication = haskey(env, "JULIAFOREVER_CREDENTIAL") ? (environment=env["JULIAFOREVER_CREDENTIAL"],) : (;)
    fast = (; (name => env[variable] for (name, variable) in (:model => "JULIAFOREVER_FAST_MODEL", :thinking => "JULIAFOREVER_FAST_THINKING") if haskey(env, variable))...)
    codex = haskey(env, "JULIAFOREVER_CODEX") ? (enabled=parse(Bool, lowercase(env["JULIAFOREVER_CODEX"])),) : (;)
    (; model, authentication, fast, codex)
end

function basesettings(env)
    defaults = Base.structdiff(DEFAULTS, NamedTuple{(:app, :providers, :keybindings)})
    pricing = merge(defaults.pricing, (; cache_path=pricecachepath(env)))
    merge(defaults, (; pricing, authentication=(;), tools=basetools(),
        prices=nothing, options=(;), keys=()))
end

defaultsettings(env=ENV) = resolvesettings(mergesettings(basesettings(env), environmentsettings(env)))

function Agent(; env=ENV, plugins=baseplugins(), settings=defaultsettings(env), registry=PluginRegistry(), entries=get(settings, :pluginentries, (;)))
    services = searchservices(settings.web_search.services, env)
    pluginentries = merge(services, entries)
    plugins = merge(instantiateplugins(services, (; env)), plugins)
    settings = merge(settings, (; pluginentries, tools=merge(plugintools(pluginentries), settings.tools)))
    haskey(settings, :plugins) ? configure!(registry, plugins, settings) : Agent(plugins, settings)
end

function Agent(path::AbstractString; root=pwd(), directory=joinpath(root, ".juliaforever"), plugins=baseplugins(; root, directory), overrides=(;))
    profile = loadsettings(path)
    values = plugins.settings((defaults=mergesettings(basesettings(ENV), environmentsettings(ENV)), profile, overrides))
    composeagent(plugins, values; root, directory, pluginbase=dirname(abspath(path)))
end

function resolvesettings(values)
    model = Model(values.model)
    authentication = Authentication(values.authentication, model)
    merge(values, (; model, authentication, mesh=meshsettings(values.mesh),
        read=readsettings(get(values, :read, (;))), shell=shellsettings(get(values, :shell, (;))),
        responses=responsesettings(get(values, :responses, (;))), intro=introsettings(get(values, :intro, (;))),
        model_catalogue=cataloguepolicy(values), pricing=pricing(get(values, :pricing, (;))), web=websettings(get(values, :web, (;)))))
end
