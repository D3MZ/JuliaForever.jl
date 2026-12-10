function baseplugins(; root=pwd(), directory=joinpath(root, ".juliaforever"))
    instantiateplugins(DEFAULTENTRIES, (; root, directory))
end

"""A plugin layer selecting grouped turn activity or flat tool cards in the terminal."""
function terminalactivityprofile(style=:grouped)
    activitygrouped(style)
    terminal = (args...; options...) -> launchterminal(args...; activity_style=style, options...)
    (; terminal)
end

"""OpenAI's native Responses API, using a key or jf's own ChatGPT login."""
openaiprofile(; subscription=false) = (model=(protocol=subscription ? :chatgpt : :openai,),)

"""OpenRouter's native Responses API, using OPENROUTER_API_KEY."""
openrouterprofile() = (model=(protocol=:openrouter,),)

"""Enable Codex media alongside any provider, or also use Codex for inference."""
codexprofile(; inference=true) = merge(inference ? (model=(protocol=:codex,),) : (;), (codex=(enabled=true,),))

codexmode(settings) = get(get(settings, :codex, (;)), :enabled, "auto")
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
    required = (runrequirements()..., hostrequirements()..., configurationrequirements()...)
    blocked = intersect(required, excluded)
    isempty(blocked) || throw(ArgumentError("Cannot disable required plugin roles: $(join(blocked, ", "))."))
    entries = merge(BUILTINENTRIES, extensions)
    settings = settingsconfiguration(values)
    settings = merge(settings, (; pluginentries=extensions, tools=merge(plugintools(extensions), settings.tools)))
    plugins = merge(instantiateplugins(withoutroles(extensions, excluded), (; root, directory, env)), plugins)
    route = Val(settings.model.protocol)
    if route isa NativeResponses && plugins.provider === provider
        plugins = merge(plugins, (; provider=Base.Fix1(provider, route)))
    end
    if codexenabled(settings)
        mediadirectory = plugins.journal isa Journal ? plugins.journal.directory : directory
        options = (; directory=mediadirectory, env, root, codex=true)
        plugins = merge(instantiateplugins((entries.image_generation, entries.dictation, entries.live_voice), options), plugins)
        settings = merge(settings, (; tools=merge(entries.image_generation.tools, settings.tools)))
    elseif !isempty(get(env, "OPENAI_API_KEY", ""))
        plugins = merge(instantiateplugins((entries.live_voice,), (; env)), plugins)
    end
    agentprofile(AgentSpec(withoutroles(plugins, excluded), settings))
end

function environmentconfiguration(env)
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

function defaultconfiguration(env=ENV)
    defaults = (; model=(protocol=:chat, model=""), fast=(model="", thinking="low"), authentication=(;), system="You are Julia Forever, a coding assistant working in a local workspace. Read known paths directly instead of listing first; avoid system-wide searches. Batch independent tool calls; wait for a write or command to finish before reading its output. Save a working artifact early. When a command generates a screenshot or render, use shell's image option to inspect it in the same result. Verify the requested deliverable and hand it off once the checks pass. Spawn independent agents with explicit context when useful.", tools=basetools(), tool_results=(inline_bytes=2048,), skills=(roots=(), selected=()), prices=nothing, limits=(turns=Inf, tokens=Inf), options=(;), keys=(), theme=Tachikoma.theme().name)
    configuration(defaults, environmentconfiguration(env))
end

defaultsettings() = settingsconfiguration(defaultconfiguration())
AgentSpec(; plugins=baseplugins(), settings=defaultsettings()) = AgentSpec(plugins, settings)

configurationrequirements() = (:configuration,)

function configuredagent(path; root=pwd(), directory=joinpath(root, ".juliaforever"), plugins=baseplugins(; root, directory), overrides=(;))
    profile = readconfig(path)
    requireplugins(plugins, configurationrequirements())
    values = plugins.configuration((defaults=defaultconfiguration(), profile, overrides))
    composeagent(plugins, values; root, directory, pluginbase=dirname(abspath(path)))
end

function settingsconfiguration(values)
    bytes = resultbudget(values)
    bytes === nothing || (bytes isa Int && bytes >= 0) || throw(ArgumentError("tool_results.inline_bytes must be a nonnegative integer or \"unlimited\"."))
    model = modelconfiguration(values.model)
    authentication = authenticationconfiguration(values.authentication, model.protocol)
    merge(values, (; model, authentication, read=readsettings(get(values, :read, (;))), shell=shellsettings(get(values, :shell, (;))), responses=responseconfig(get(values, :responses, (;))), intro=introsettings(get(values, :intro, (;)))))
end

modelconfiguration(model::Model) = model
modelconfiguration(model::NamedTuple) = Model(; merge(model, (; protocol=Symbol(get(model, :protocol, :chat))))...)
authenticationconfiguration(authentication::Authentication, protocol) = authentication
authenticationconfiguration(authentication::NamedTuple, protocol) = Authentication(; merge(authentication, (; protocol=Symbol(get(authentication, :protocol, protocol))))...)
