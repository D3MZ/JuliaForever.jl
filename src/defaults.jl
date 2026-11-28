function baseplugins(; root=pwd(), directory=joinpath(root, ".juliaforever"))
    (; policy=nextactions, context, provider, authentication=authheaders, tools=toolplan, code=CodeMode(), files=FileTools(root), shell=ShellTools(root), journal=Journal(directory), logging=lognotice, skills=loadskills, spawn=spawnplan, usage, limits, configuration, keybindings, commands=command, terminal=launchterminal, web=serveweb, cli=launchcli)
end

function defaultsettings()
    protocol = Symbol(get(ENV, "JULIAFOREVER_PROTOCOL", "chat"))
    model = Model(; protocol, endpoint=get(ENV, "JULIAFOREVER_ENDPOINT", defaultendpoint(Val(protocol))), model=get(ENV, "JULIAFOREVER_MODEL", ""))
    authentication = Authentication(protocol=model.protocol, environment=get(ENV, "JULIAFOREVER_CREDENTIAL", credentialname(Val(protocol))))
    (; model, authentication, system="You are Julia Forever. Use tools for external work. Spawn independent agents with explicit context when useful.", tools=basetools(), skills=(roots=(), selected=()), prices=nothing, limits=(turns=Inf, tokens=Inf), options=(;), keys=())
end

AgentSpec(; plugins=baseplugins(), settings=defaultsettings()) = AgentSpec(plugins, settings)

function configuredagent(path; plugins=baseplugins(), overrides=(;))
    profile = readconfig(path)
    values = plugins.configuration((defaults=defaultsettings(), profile, overrides))
    model = modelconfiguration(values.model)
    authentication = authenticationconfiguration(values.authentication)
    AgentSpec(plugins, merge(values, (; model, authentication)))
end

modelconfiguration(model::Model) = model
modelconfiguration(model::NamedTuple) = Model(; merge(model, (; protocol=Symbol(get(model, :protocol, :chat))))...)
authenticationconfiguration(authentication::Authentication) = authentication
authenticationconfiguration(authentication::NamedTuple) = Authentication(; merge(authentication, (; protocol=Symbol(get(authentication, :protocol, :chat))))...)
