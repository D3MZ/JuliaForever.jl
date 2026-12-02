function baseplugins(; root=pwd(), directory=joinpath(root, ".juliaforever"))
    (; policy=nextactions, context, provider, authentication=authheaders, tools=toolplan, code=CodeMode(), files=FileTools(root), shell=ShellTools(root), journal=Journal(directory), logging=lognotice, skills=loadskills, spawn=spawnplan, usage, limits, configuration, keybindings, commands=command, terminal=launchterminal, web=serveweb, cli=launchcli)
end

function defaultconfiguration()
    protocol = Symbol(get(ENV, "JULIAFOREVER_PROTOCOL", "chat"))
    model = (; protocol, model=get(ENV, "JULIAFOREVER_MODEL", ""), (name => ENV[variable] for (name, variable) in (:endpoint => "JULIAFOREVER_ENDPOINT",) if haskey(ENV, variable))...)
    authentication = (; (name => ENV[variable] for (name, variable) in (:environment => "JULIAFOREVER_CREDENTIAL",) if haskey(ENV, variable))...)
    (; model, authentication, system="You are Julia Forever. Use tools for external work. Spawn independent agents with explicit context when useful.", tools=basetools(), skills=(roots=(), selected=()), prices=nothing, limits=(turns=Inf, tokens=Inf), options=(;), keys=())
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
