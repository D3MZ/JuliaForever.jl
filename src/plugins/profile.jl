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
function codexenabled(settings, mode)
    mode == "auto" || throw(ArgumentError("codex.enabled must be true, false, or \"auto\""))
    Val(settings.model.protocol) isa Codex || Sys.which("codex") !== nothing
end

function composeagent(plugins, values; env=ENV, root=pwd(), directory=joinpath(root, ".juliaforever"), pluginbase=root)
    selection = get(values, :plugins, (;))
    extensions = discoverplugins(BUILTINENTRIES, get(selection, :roots, ()), pluginbase)
    excluded = map(Symbol, get(selection, :disabled, ()))
    required = (runrequirements()..., hostrequirements()..., settingsrequirements()...)
    blocked = intersect(required, excluded)
    isempty(blocked) || throw(ArgumentError("Cannot disable required plugin roles: $(join(blocked, ", "))."))
    entries = merge(BUILTINENTRIES, extensions)
    settings = resolvesettings(values)
    settings = merge(settings, (; pluginentries=extensions, tools=merge(plugintools(extensions), settings.tools)))
    plugins = merge(instantiateplugins(withoutroles(extensions, excluded), (; root, directory, env)), plugins)
    route = Val(settings.model.protocol)
    if route isa NativeResponses && (plugins.provider isa Provider || plugins.provider === provider)
        plugins = merge(plugins, (; provider=Fix1(provider, route)))
    end
    if codexenabled(settings)
        mediadirectory = plugins.journal isa Journal ? plugins.journal.directory : directory
        options = (; directory=mediadirectory, env, root, codex=true, voice=get(settings, :live_voice, DEFAULTS.live_voice))
        plugins = merge(instantiateplugins((entries.image_generation, entries.dictation, entries.live_voice), options), plugins)
        settings = merge(settings, (; tools=merge(entries.image_generation.tools, settings.tools)))
    elseif !isempty(get(env, credentialname(Val(:openai)), ""))
        plugins = merge(instantiateplugins((entries.live_voice,), (; env, voice=get(settings, :live_voice, DEFAULTS.live_voice))), plugins)
    end
    tools = (; (entry for entry in pairs(settings.tools) if last(entry).owner ∉ excluded)...)
    agent = agentprofile(Agent(withoutroles(plugins, excluded), merge(settings, (; tools))))
    meshagent(agent, root, directory)
end

function environmentsettings(env)
    model = (; (name => env[variable] for (name, variable) in (:protocol => "JULIAFOREVER_PROTOCOL", :model => "JULIAFOREVER_MODEL", :endpoint => "JULIAFOREVER_ENDPOINT", :thinking => "JULIAFOREVER_THINKING") if haskey(env, variable))...)
    authentication = haskey(env, "JULIAFOREVER_CREDENTIAL") ? (environment=env["JULIAFOREVER_CREDENTIAL"],) : (;)
    fast = (; (name => env[variable] for (name, variable) in (:model => "JULIAFOREVER_FAST_MODEL", :thinking => "JULIAFOREVER_FAST_THINKING") if haskey(env, variable))...)
    codex = (;)
    if haskey(env, "JULIAFOREVER_CODEX")
        value = lowercase(env["JULIAFOREVER_CODEX"])
        value in ("0", "1", "false", "true") || throw(ArgumentError("Set JULIAFOREVER_CODEX to 0 or 1"))
        codex = (enabled=value in ("1", "true"),)
    end
    (; model, authentication, fast, codex)
end

function basesettings(env)
    defaults = Base.structdiff(DEFAULTS, NamedTuple{(:app, :providers, :keybindings)})
    pricing = merge(defaults.pricing, (; cache_path=pricecachepath(env)))
    merge(defaults, (; pricing, authentication=(;), tools=basetools(),
        prices=nothing, options=(;), keys=(), theme=theme().name))
end

defaultsettings(env=ENV) = resolvesettings(mergesettings(basesettings(env), environmentsettings(env)))
Agent(; plugins=baseplugins(), settings=defaultsettings()) = Agent(plugins, settings)

settingsrequirements() = (:settings,)

function Agent(path::AbstractString; root=pwd(), directory=joinpath(root, ".juliaforever"), plugins=baseplugins(; root, directory), overrides=(;))
    profile = loadsettings(path)
    requireplugins(plugins, settingsrequirements())
    values = plugins.settings((defaults=mergesettings(basesettings(ENV), environmentsettings(ENV)), profile, overrides))
    composeagent(plugins, values; root, directory, pluginbase=dirname(abspath(path)))
end

function resolvesettings(values)
    bytes = resultbudget(values)
    bytes === nothing || (bytes isa Int && bytes >= 0) || throw(ArgumentError("tool_results.inline_bytes must be a nonnegative integer or \"unlimited\"."))
    model = Model(values.model)
    authentication = Authentication(values.authentication, model.protocol)
    merge(values, (; model, authentication, mesh=meshsettings(values.mesh),
        read=readsettings(get(values, :read, (;))), shell=shellsettings(get(values, :shell, (;))),
        responses=responsesettings(get(values, :responses, (;))), intro=introsettings(get(values, :intro, (;))),
        model_catalogue=cataloguepolicy(values), pricing=pricing(get(values, :pricing, (;))), web=websettings(get(values, :web, (;)))))
end
