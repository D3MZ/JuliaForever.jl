terminalsettings(callback::HostSubmission) = settings(callback.x)
terminalplugins(callback::HostSubmission) = pluginprofile(callback.x.registry).plugins

function appterminal(host; launch=nothing, options...)
    agent = hoststate(host).agent
    requireplugins(agent.plugins, (:terminal, :keybindings))
    bindings = agent.plugins.keybindings(agent.settings.keys)
    initial = terminalview(activesession(host))
    frontend = something(launch, agent.plugins.terminal)
    builtin = frontend in (Terminal, launchterminal)
    builtin && activity!(host)
    describe = builtin ? nothing : call -> describecall(hoststate(host).agent, call)
    web = websettings(get(agent.settings, :web, (;)))
    terminal = get(agent.settings, :terminal, DEFAULTS.terminal)
    localweb = web.enabled && haskey(agent.plugins, :web) && agent.plugins.terminal === launchterminal ? (; web=TerminalWeb(announce -> startweb(host, web.port, announce))) : (;)
    ui = builtin ? (; activity_style=Symbol(terminal.activity_style), terminal.mouse, terminal.slice_events) : (;)
    frontend(Fix1(submit, host), initial; bindings, events=host.events, describe, localweb..., ui..., options...)
end

appintro(load, settings) = Intro(() -> appterminal(load(); launch=Terminal), settings)

function appterminal(; path=apppreferences(), options...)
    saved = loadapppreferences(path)
    intro = introsettings(get(saved, :intro, (;)))
    load = () -> apphost(; path, saved)
    fps = get(get(saved, :terminal, (;)), :fps, DEFAULTS.terminal.fps)
    intro.enabled ? terminalapp(appintro(load, intro); fps, options...) : appterminal(load(); fps, options...)
end
