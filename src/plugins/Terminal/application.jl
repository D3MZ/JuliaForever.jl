terminalsettings(callback::HostSubmission) = settings(callback.x)
terminalplugins(callback::HostSubmission) = pluginprofile(callback.x.registry).plugins

function appterminal(host; launch=nothing, options...)
    agent = hoststate(host).agent
    bindings = agent.plugins.keybindings(agent.settings.keys)
    initial = terminalview(activesession(host))
    frontend = something(launch, agent.plugins.terminal)
    ui = if frontend in (Terminal, launchterminal)
        activity!(host)
        terminal = get(agent.settings, :terminal, DEFAULTS.terminal)
        (; describe=nothing, activity_style=Symbol(terminal.activity_style), terminal.mouse, terminal.slice_events)
    else
        (; describe=call -> describecall(hoststate(host).agent, call))
    end
    web = websettings(get(agent.settings, :web, (;)))
    localweb = web.enabled && haskey(agent.plugins, :web) && agent.plugins.terminal === launchterminal ? (; web=TerminalWeb(announce -> startweb(host, web.port, announce))) : (;)
    frontend(Fix1(submit, host), initial; bindings, events=subscribe(host), localweb..., ui..., options...)
end

function appintro(load, settings)
    Intro(settings) do viewport
        model = appterminal(load(); launch=Terminal, viewport)
        terminalbuffer(model; width=first(viewport), height=last(viewport))
        model
    end
end

appintro(path::Union{Nothing,AbstractString}, settings) = appintro(() -> apphost(; path), settings)

function appterminal(; path=apppreferences(), options...)
    saved = loadpreferences(path)
    intro = introsettings(get(saved, :intro, (;)))
    fps = get(get(saved, :terminal, (;)), :fps, DEFAULTS.terminal.fps)
    intro.enabled ? terminalapp(appintro(path, intro); fps, options...) : appterminal(apphost(; path, saved); fps, options...)
end
