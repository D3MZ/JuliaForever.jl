const APP_VERSION = Base.pkgversion(@__MODULE__)

apppreferences(env=ENV) = get(env, "JF_CONFIG", joinpath(get(env, "XDG_CONFIG_HOME", joinpath(homedir(), ".config")), "jf", "preferences.toml"))
loadpreferences(::Nothing) = (;)
loadpreferences(path) = isfile(path) ? loadsettings(path) : (;)

tomlvalues(value) = value
tomlvalues(value::NamedTuple) = Dict(string(key) => tomlvalues(entry) for (key, entry) in pairs(value))
tomlvalues(value::Tuple) = [tomlvalues(entry) for entry in value]

function saveapppreferences(path, protocol, patch)
    model = haskey(patch, :model) ? (models=(; protocol => patch.model),) : (;)
    fast = haskey(patch, :fast) ? (fastmodels=(; protocol => patch.fast),) : (;)
    shared = (; (key => value for (key, value) in pairs(patch) if key ∉ (:model, :fast))...)
    saved = mergesettings(loadpreferences(path), merge(model, fast, shared))
    atomicwrite(io -> TOML.print(io, tomlvalues(saved); sorted=true), path)
    saved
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
    overrides = environmentsettings(env)
    globalmodel = get(saved, :model, (;))
    protocol = Symbol(get(overrides.model, :protocol, get(globalmodel, :protocol, DEFAULTS.app.protocol)))
    defaults = mergesettings(basesettings(env), (model=get(DEFAULTS.app.models, protocol, (;)), fast=get(DEFAULTS.app.fastmodels, protocol, (;))))
    globalmodel = Symbol(get(globalmodel, :protocol, protocol)) === protocol ? globalmodel : (;)
    model = mergesettings(merge(globalmodel, (; protocol)), get(get(saved, :models, (;)), protocol, (;)))
    selected = get(overrides.model, :model, get(model, :model, defaults.model.model))
    selected == defaults.model.model || (defaults = mergesettings(defaults, (model=(thinking=DEFAULTS.model.thinking,),)))
    fast = mergesettings(get(saved, :fast, (;)), get(get(saved, :fastmodels, (;)), protocol, (;)))
    web = get(saved, :web, (;))
    web = merge((; enabled=get(get(saved, :pairing, (;)), :enabled, DEFAULTS.web.enabled)), web)
    profile = merge(saved, (; model, fast, web))
    values = plugins.settings((; defaults, profile, overrides))
    cloudflare = CloudflareSettings(; values.cloudflare...)
    pluginbase = path === nothing ? root : dirname(abspath(path))
    composeagent(merge(cloudflareplugins(cloudflare, env), plugins), merge(values, (; cloudflare)); env, root, directory, pluginbase)
end

function apphost(; path=apppreferences(), env=ENV, repair=true, options...)
    save = path === nothing ? lastargument : Fix1(saveapppreferences, abspath(path))
    agent = appagent(; path, env, options...)
    service = repair === true ? RepairService(agent.settings.performance; env) : repair
    Host(agent; savepreferences=save, repair=service)
end

lastargument(arguments...) = last(arguments)

function modeldescription(model)
    route = model.protocol === :chatgpt ? :openai : model.protocol
    mode = subscription(model) ? " sub" : ""
    effort = supportsreasoning(model) && !isempty(model.thinking) ? " • $(model.thinking)" : ""
    "($route$mode) $(model.model)$effort"
end

websettings(options) = websettings(WebSettings(; options...))
function websettings(settings::WebSettings)
    all(port -> 0 <= port <= 65535, (settings.port, settings.standalone_port, settings.proxy_port)) || throw(ArgumentError("Set web ports to 0–65535."))
    settings.device_seconds > 0 && settings.invitation_seconds > 0 || throw(ArgumentError("Device and invitation lifetimes must be positive."))
    isempty(settings.https_origin) || occursin(r"^https://[a-z0-9.-]+(:[0-9]+)?$", settings.https_origin) || throw(ArgumentError("Set web.https_origin to an HTTPS origin without a trailing slash."))
    settings
end

settingsfields(settings) = NamedTuple{fieldnames(typeof(settings))}(ntuple(index -> getfield(settings, index), fieldcount(typeof(settings))))

function settingsdescription(settings)
    fast = fastsettings(settings)
    fastlabel = fastenabled(settings) ? "$(fast.model) • $(thinkingcaption(fast.thinking))" : "Off"
    bytes = resultbudget(settings)
    results = bytes === nothing ? "unlimited inline" : "up to $bytes bytes inline"
    sections = (:web, :cloudflare, :read, :shell, :limits, :intro, :responses, :pricing, :model_catalogue, :terminal, :performance, :codex, :live_voice, :questions, :automations, :keychain, :mesh)
    fields = (; (name => settingsfields(get(settings, name, get(DEFAULTS, name, (;)))) for name in sections)...)
    model = settings.model
    fields = merge(fields, (model=(; protocol=string(model.protocol), model.endpoint, model.cache_affinity),
        authentication=(; settings.authentication.environment)))
    preferences = sprint(io -> TOML.print(io, tomlvalues(fields); sorted=true))
    "Regular: $(modeldescription(settings.model))\nFast: $fastlabel\nTool results: $results\nTheme: $(themelabel(palette(settings)))\nSkills: $(join(settings.skills.selected, ", "))\n\n$(apppreferences())\n$preferences"
end

terminalsettings(callback::HostSubmission) = settings(callback.x)
terminalplugins(callback::HostSubmission) = registrystate(callback.x.registry).plugins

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
    ui = frontend in (Terminal, launchterminal) ? (; activity_style=Symbol(terminal.activity_style), terminal.mouse, terminal.slice_events) : (;)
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

webpublisher(plugin) = plugin
webpublisher(::DisabledCapability) = nothing

function startweb(harness, port, announce)
    plugins = hoststate(harness).agent.plugins
    requireplugins(plugins, webrequirements())
    if plugins.web === serveweb
        web = settings(harness).web
        publisher = isempty(web.https_origin) ? webpublisher(get(plugins, :cloudflare, nothing)) : WebProxy(web.https_origin, web.proxy_port)
        serveweb(harness; port, publisher, announce)
    else
        server = serveweb(harness; host="127.0.0.1", port)
        announce(Val(:local), WebLink(weburl(server)))
        server
    end
end

function announceweb(output, ::Val{:local}, link)
    println(output, "Listening at ", link.url, " (Ctrl+C to stop).")
    flush(output)
    link
end

function announceweb(output, ::Val{:remote}, publication::WebPublication)
    link = publication.link
    if link !== nothing
        println(output, "HTTPS sign-in: ", link.url)
        flush(output)
    end
    publication
end

function appweb(harness=apphost(; directory=joinpath(pwd(), ".juliaforever", "web")); port=settings(harness).web.standalone_port, output=stdout)
    startweb(harness, port, Fix1(announceweb, output))
end

const APP_USAGE = "Usage: jf [web [PORT] | mesh CONFIG | keychain add NAME METHOD HTTPS_URL | keychain remove NAME | login | logout | --help | --version | --settings]\n`jf login`: sign in. `jf web`: browser. `jf mesh CONFIG`: peer daemon. No arguments: terminal."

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
            println(output, "Open in your browser to sign in with ChatGPT:\n\n", url, "\n\nWaiting (Ctrl-C cancels)…")
            flush(output)
            url
        end)
    end
end

function appprint(text, output=stdout, status=0)
    println(output, text)
    status
end

appcommand(::Val, arguments) = appprint(APP_USAGE, stderr, 2)
appcommand(::Val{Symbol("--version")}, ::Tuple{}) = appprint(APP_VERSION)
appcommand(::Val{Symbol("--settings")}, ::Tuple{}) = appprint(settingsdescription(appagent().settings))
appcommand(::Val{:login}, ::Tuple{}) = applogin()
appcommand(::Val{:logout}, ::Tuple{}) = appauth(chatgptlogout, "Removed jf's local ChatGPT sign-in.")
appcommand(::Union{Val{Symbol("--help")},Val{Symbol("-h")}}, ::Tuple{}) = appprint(APP_USAGE)
function appcommand(::Val{Symbol("--replay-intro")}, arguments::NTuple{4,AbstractString})
    staged, columns, rows, fps = arguments
    JSON.print(stdout, replayintro(parse(Bool, staged), (parse(Int, columns), parse(Int, rows)), parse(Float64, fps)))
    0
end

function appcommand(::Val{Symbol("--replay-chat")}, arguments::NTuple{5,AbstractString})
    sliced, columns, rows, fps, notices = arguments
    JSON.print(stdout, replaychat(parse(Bool, sliced), (parse(Int, columns), parse(Int, rows)), parse(Float64, fps), parse(Int, notices)))
    0
end
appcommand(::Val{:web}, ::Tuple{}) = appwebport()
appcommand(::Val{:web}, arguments::Tuple{AbstractString}) = appwebport(tryparse(Int, only(arguments)))

function appwebport(port=missing)
    if ismissing(port) || (port isa Int && 0 <= port <= 65535)
        Base.exit_on_sigint(true)
        server = ismissing(port) ? appweb() : appweb(; port)
        atexit(() -> stopweb(server))
        wait(server)
        0
    else
        appprint("Usage: jf web [PORT] (0–65535; 0 picks a free port)", stderr, 2)
    end
end

function julia_main()::Cint
    if isempty(ARGS)
        appterminal()
        0
    else
        appcommand(Val(Symbol(first(ARGS))), Tuple(Iterators.drop(ARGS, 1)))
    end
end
