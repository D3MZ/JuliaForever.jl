function baseplugins(; root=pwd(), directory=joinpath(root, ".juliaforever"))
    (; policy=nextactions, context, provider, authentication=authheaders, tools=toolplan, code=CodeMode(), files=FileTools(root), shell=ShellTools(root), journal=Journal(directory), logging=lognotice, skills=loadskills, spawn=spawnplan, usage, limits, configuration, keybindings, commands=command, terminal=launchterminal, web=serveweb, cli=launchcli)
end

"""A plugin layer selecting grouped turn activity or flat tool cards in the terminal."""
function terminalactivityprofile(style=:grouped)
    activitygrouped(style)
    terminal = (args...; options...) -> launchterminal(args...; activity_style=style, options...)
    (; terminal)
end

function environmentconfiguration(env)
    model = (; (name => env[variable] for (name, variable) in (:protocol => "JULIAFOREVER_PROTOCOL", :model => "JULIAFOREVER_MODEL", :endpoint => "JULIAFOREVER_ENDPOINT", :thinking => "JULIAFOREVER_THINKING") if haskey(env, variable))...)
    authentication = haskey(env, "JULIAFOREVER_CREDENTIAL") ? (environment=env["JULIAFOREVER_CREDENTIAL"],) : (;)
    fast = (; (name => env[variable] for (name, variable) in (:model => "JULIAFOREVER_FAST_MODEL", :thinking => "JULIAFOREVER_FAST_THINKING") if haskey(env, variable))...)
    (; model, authentication, fast)
end

function defaultconfiguration(env=ENV)
    defaults = (; model=(protocol=:chat, model=""), fast=(model="", thinking="low"), authentication=(;), system="You are Julia Forever. Use tools for external work. Spawn independent agents with explicit context when useful.", tools=basetools(), skills=(roots=(), selected=()), prices=nothing, limits=(turns=Inf, tokens=Inf), options=(;), keys=())
    configuration(defaults, environmentconfiguration(env))
end

defaultsettings() = settingsconfiguration(defaultconfiguration())
AgentSpec(; plugins=baseplugins(), settings=defaultsettings()) = AgentSpec(plugins, settings)

function configuredagent(path; plugins=baseplugins(), overrides=(;))
    profile = readconfig(path)
    values = plugins.configuration((defaults=defaultconfiguration(), profile, overrides))
    AgentSpec(plugins, settingsconfiguration(values))
end

function settingsconfiguration(values)
    model = modelconfiguration(values.model)
    authentication = authenticationconfiguration(values.authentication, model.protocol)
    merge(values, (; model, authentication))
end

modelconfiguration(model::Model) = model
modelconfiguration(model::NamedTuple) = Model(; merge(model, (; protocol=Symbol(get(model, :protocol, :chat))))...)
authenticationconfiguration(authentication::Authentication, protocol) = authentication
authenticationconfiguration(authentication::NamedTuple, protocol) = Authentication(; merge(authentication, (; protocol=Symbol(get(authentication, :protocol, protocol))))...)
