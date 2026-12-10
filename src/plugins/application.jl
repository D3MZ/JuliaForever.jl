const APP_VERSION = Base.pkgversion(@__MODULE__)

apppreferences(env=ENV) = get(env, "JF_CONFIG", joinpath(get(env, "XDG_CONFIG_HOME", joinpath(homedir(), ".config")), "jf", "preferences.toml"))
loadpreferences(::Nothing) = (;)
loadpreferences(path) = isfile(path) ? readconfig(path) : (;)

tomlvalues(value) = value
tomlvalues(value::NamedTuple) = Dict(string(key) => tomlvalues(entry) for (key, entry) in pairs(value))
tomlvalues(value::Tuple) = [tomlvalues(entry) for entry in value]

function saveapppreferences(path, protocol, patch)
    model = haskey(patch, :model) ? (models=(; protocol => patch.model),) : (;)
    fast = haskey(patch, :fast) ? (fastmodels=(; protocol => patch.fast),) : (;)
    shared = (; (key => value for (key, value) in pairs(patch) if key ∉ (:model, :fast))...)
    saved = configuration(loadpreferences(path), merge(model, fast, shared))
    atomicwrite(io -> TOML.print(io, tomlvalues(saved); sorted=true), path)
end

function loadapppreferences(path)
    try
        loadpreferences(path)
    catch error
        error isa TOML.ParserError || rethrow()
        @warn "Ignoring invalid Julia Forever preferences" path
        (;)
    end
end

function appagent(; path=apppreferences(), saved=loadapppreferences(path), env=ENV, root=pwd(), directory=joinpath(root, ".juliaforever"),
                  plugins=merge(baseplugins(; root, directory), (; logging=RunLog(joinpath(directory, "events.jsonl")))))
    overrides = environmentconfiguration(env)
    globalmodel = get(saved, :model, (;))
    protocol = Symbol(get(overrides.model, :protocol, get(globalmodel, :protocol, DEFAULTS.app.protocol)))
    defaults = configuration(baseconfiguration(env), (model=get(DEFAULTS.app.models, protocol, (;)), fast=get(DEFAULTS.app.fastmodels, protocol, (;))))
    globalmodel = Symbol(get(globalmodel, :protocol, protocol)) === protocol ? globalmodel : (;)
    model = configuration(merge(globalmodel, (; protocol)), get(get(saved, :models, (;)), protocol, (;)))
    selected = get(overrides.model, :model, get(model, :model, defaults.model.model))
    selected == defaults.model.model || (defaults = configuration(defaults, (model=(thinking=DEFAULTS.model.thinking,),)))
    fast = configuration(get(saved, :fast, (;)), get(get(saved, :fastmodels, (;)), protocol, (;)))
    web = get(saved, :web, (;))
    web = merge((; enabled=get(get(saved, :pairing, (;)), :enabled, DEFAULTS.web.enabled)), web)
    profile = merge(saved, (; model, fast, web))
    values = plugins.configuration((; defaults, profile, overrides))
    cloudflare = CloudflareSettings(; values.cloudflare...)
    pluginbase = path === nothing ? root : dirname(abspath(path))
    composeagent(merge(cloudflareplugins(cloudflare, env), plugins), merge(values, (; cloudflare)); env, root, directory, pluginbase)
end

function apphost(; path=apppreferences(), options...)
    save = path === nothing ? Returns(nothing) : Base.Fix1(saveapppreferences, abspath(path))
    Host(appagent(; path, options...); savepreferences=save)
end

function modeldescription(model)
    route = model.protocol === :chatgpt ? :openai : model.protocol
    mode = subscription(model) ? " sub" : ""
    effort = supportsreasoning(model) && !isempty(model.thinking) ? " • $(model.thinking)" : ""
    "($route$mode) $(model.model)$effort"
end

websettings(options) = websettings(WebSettings(; options...))
function websettings(settings::WebSettings)
    all(port -> 0 <= port <= 65535, (settings.port, settings.standalone_port)) || throw(ArgumentError("Set web ports to 0–65535."))
    settings
end

settingsfields(settings) = (; (key => getfield(settings, key) for key in fieldnames(typeof(settings)))...)

function settingsdescription(settings)
    fast = fastsettings(settings)
    fastlabel = fastenabled(settings) ? "$(fast.model) • $(thinkingcaption(fast.thinking))" : "Off"
    bytes = resultbudget(settings)
    results = bytes === nothing ? "unlimited inline" : "up to $bytes bytes inline"
    sections = (:web, :cloudflare, :read, :shell, :limits, :intro, :responses, :pricing, :model_catalogue, :terminal, :codex, :live_voice)
    fields = (; (name => settingsfields(get(settings, name, get(DEFAULTS, name, (;)))) for name in sections)...)
    model = settings.model
    fields = merge(fields, (model=(; protocol=string(model.protocol), model.endpoint, model.cache_affinity),
        authentication=(; settings.authentication.environment)))
    preferences = sprint(io -> TOML.print(io, tomlvalues(fields); sorted=true))
    "Regular: $(modeldescription(settings.model))\nFast: $fastlabel\nTool results: $results\nTheme: $(themelabel(palette(settings)))\nSkills: $(join(settings.skills.selected, ", "))\n\n$(apppreferences())\n$preferences"
end

terminalsettings(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = settings(callback.x)
terminalplugins(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = hoststate(callback.x).agent.plugins

function appterminal(host; launch=nothing, options...)
    agent = hoststate(host).agent
    requireplugins(agent.plugins, (:terminal, :keybindings))
    bindings = agent.plugins.keybindings(agent.settings.keys)
    initial = terminalview(activesession(host))
    describe = call -> describecall(hoststate(host).agent, call)
    frontend = something(launch, agent.plugins.terminal)
    web = websettings(get(agent.settings, :web, (;)))
    terminal = get(agent.settings, :terminal, DEFAULTS.terminal)
    localweb = web.enabled && haskey(agent.plugins, :web) && agent.plugins.terminal === launchterminal ? (; web=TerminalWeb(announce -> startweb(host, web.port, announce))) : (;)
    ui = frontend in (Terminal, launchterminal) ? (; activity_style=Symbol(terminal.activity_style), terminal.mouse) : (;)
    frontend(Base.Fix1(submit, host), initial; bindings, events=host.events, describe, localweb..., ui..., options...)
end

appintro(load, settings) = Intro(() -> appterminal(load(); launch=Terminal), settings)

function appterminal(; path=apppreferences(), options...)
    saved = loadapppreferences(path)
    intro = introsettings(get(saved, :intro, (;)))
    load = () -> apphost(; path, saved)
    fps = get(get(saved, :terminal, (;)), :fps, DEFAULTS.terminal.fps)
    intro.enabled ? terminalapp(appintro(load, intro); fps, options...) : appterminal(load(); fps, options...)
end

webpublisher(plugin) = plugin
webpublisher(::DisabledCapability) = nothing

function startweb(harness, port, announce)
    plugins = hoststate(harness).agent.plugins
    requireplugins(plugins, webrequirements())
    if plugins.web === serveweb
        publisher = webpublisher(get(plugins, :cloudflare, nothing))
        serveweb(harness; port, publisher, announce)
    else
        server = serveweb(harness; host="127.0.0.1", port)
        announce(Val(:local), WebLink(weburl(server)))
        server
    end
end

function announceweb(output, ::Val{:local}, link)
    println(output, "Julia Forever is listening at ", link.url, " (Ctrl+C to stop).")
    flush(output)
end

function announceweb(output, ::Val{:remote}, publication::WebPublication)
    link = publication.link
    if link !== nothing
        println(output, "HTTPS (private sign-in link): ", link.url)
        flush(output)
    end
    nothing
end

function appweb(harness=apphost(; directory=joinpath(pwd(), ".juliaforever", "web")); port=settings(harness).web.standalone_port, output=stdout)
    startweb(harness, port, Base.Fix1(announceweb, output))
end

const APP_USAGE = "Usage: jf [web [PORT] | login | logout | --help | --version | --settings]\nRun `jf login` to sign in, `jf web` for the browser UI, or launch without arguments for the terminal UI."

function appauth(operation, success; output=stdout, errors=stderr)::Cint
    try
        operation()
        println(output, success)
        0
    catch error
        error isa Union{InterruptException,ChatGPTAuthError} || rethrow()
        println(errors, error isa InterruptException ? "ChatGPT sign-in cancelled." : error.message)
        error isa InterruptException ? 130 : 1
    end
end

function applogin(; output=stdout, errors=stderr, options...)
    appauth("Signed in with ChatGPT for jf."; output, errors) do
        chatgptlogin(; options..., notify=url -> begin
            println(output, "Open this URL in your browser to sign in with ChatGPT:\n\n", url, "\n\nWaiting for sign-in (Ctrl-C to cancel)…")
            flush(output)
        end)
    end
end

function julia_main()::Cint
    if ARGS == ["--version"]
        println(APP_VERSION)
    elseif ARGS == ["--settings"]
        println(settingsdescription(appagent().settings))
    elseif ARGS == ["login"]
        return applogin()
    elseif ARGS == ["logout"]
        return appauth(chatgptlogout, "Removed jf's local ChatGPT sign-in.")
    elseif ARGS == ["--help"] || ARGS == ["-h"]
        println(APP_USAGE)
    elseif length(ARGS) == 5 && first(ARGS) == "--replay-intro"
        size = (parse(Int, ARGS[3]), parse(Int, ARGS[4]))
        JSON.print(stdout, replayintro(parse(Bool, ARGS[2]), size, parse(Float64, ARGS[5])))
    elseif !isempty(ARGS) && first(ARGS) == "web" && length(ARGS) <= 2
        port = length(ARGS) == 2 ? tryparse(Int, ARGS[2]) : nothing
        if length(ARGS) == 2 && (port === nothing || !(0 <= port <= 65535))
            println(stderr, "Usage: jf web [PORT] (0–65535; 0 picks a free port)")
            return 2
        end
        # Match Julia's script behavior in the compiled launcher: an idle
        # server can otherwise leave Ctrl+C pending on the waiting task.
        Base.exit_on_sigint(true)
        server = port === nothing ? appweb() : appweb(; port)
        atexit(() -> stopweb(server))
        wait(server)
    elseif isempty(ARGS)
        appterminal()
    else
        println(stderr, APP_USAGE)
        return 2
    end
    0
end
