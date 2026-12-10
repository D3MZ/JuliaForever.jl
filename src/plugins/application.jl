const APP_VERSION = Base.pkgversion(@__MODULE__)
const THINKING_LEVELS = ("off", "minimal", "low", "medium", "high", "xhigh", "max")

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
    mkpath(dirname(path); mode=0o700)
    mktemp(dirname(path)) do temporary, io
        TOML.print(io, tomlvalues(saved); sorted=true)
        close(io)
        Base.Filesystem.rename(temporary, path)
    end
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
    protocol = Symbol(get(overrides.model, :protocol, get(get(saved, :model, (;)), :protocol, :chatgpt)))
    defaults = defaultconfiguration(Dict{String,String}())
    subscribed = subscription(Val(protocol))
    model = subscribed ? (; protocol, model="gpt-6.2-sol", thinking="max") : (; protocol, model="")
    models = get(saved, :models, (;))
    fastmodels = get(saved, :fastmodels, (;))
    fast = (model=subscribed ? "gpt-6-luna" : "", thinking="low")
    globalmodel = get(saved, :model, (;))
    globalmodel = Symbol(get(globalmodel, :protocol, protocol)) === protocol ? globalmodel : (;)
    web = websettings(merge((enabled=get(get(saved, :pairing, (;)), :enabled, true),), get(saved, :web, (;))))
    cloudflare = CloudflareSettings(; get(saved, :cloudflare, (;))...)
    profile = (model=configuration(configuration(model, globalmodel), get(models, protocol, (;))), fast=merge(fast, get(fastmodels, protocol, (;))),
        skills=get(saved, :skills, (;)), codex=get(saved, :codex, (;)), read=get(saved, :read, (;)), shell=get(saved, :shell, (;)), responses=get(saved, :responses, (;)), tool_results=get(saved, :tool_results, (;)), limits=get(saved, :limits, (;)), theme=get(saved, :theme, defaults.theme), intro=get(saved, :intro, (;)), plugins=get(saved, :plugins, (;)), web, cloudflare)
    values = plugins.configuration((; defaults, profile, overrides))
    pluginbase = path === nothing ? root : dirname(abspath(path))
    composeagent(merge(cloudflareplugins(values.cloudflare, env), plugins), values; env, root, directory, pluginbase)
end

function apphost(; path=apppreferences(), options...)
    save = path === nothing ? Returns(nothing) : Base.Fix1(saveapppreferences, abspath(path))
    Host(appagent(; path, options...); savepreferences=save)
end

function modeldescription(model)
    route = model.protocol === :chatgpt ? :openai : model.protocol
    mode = subscription(model) ? " sub" : ""
    effort = supportsreasoning(model) ? " • $(model.thinking)" : ""
    "($route$mode) $(model.model)$effort"
end

websettings(options) = websettings(WebSettings(; options...))
function websettings(settings::WebSettings)
    0 <= settings.port <= 65535 || throw(ArgumentError("Set web.port to 0–65535."))
    settings
end

settingsfields(settings) = Dict(string(key) => getfield(settings, key) for key in fieldnames(typeof(settings)))

function settingsdescription(settings)
    fast = fastsettings(settings)
    fastlabel = fastenabled(settings) ? "$(fast.model) • $(fast.thinking)" : "Off"
    bytes = resultbudget(settings)
    results = bytes === nothing ? "unlimited inline" : "up to $bytes bytes inline"
    fields = Dict("web" => settingsfields(get(settings, :web, WebSettings())), "cloudflare" => settingsfields(get(settings, :cloudflare, CloudflareSettings())),
        "read" => settingsfields(settings.read), "shell" => settingsfields(settings.shell), "limits" => settingsfields(settings.limits),
        "intro" => settingsfields(settings.intro), "responses" => settingsfields(settings.responses), "codex" => Dict("enabled" => codexmode(settings)))
    model = settings.model
    affinity = Val(model.protocol) isa ChatGPT ? (model=(; model.cache_affinity),) : (;)
    preferences = sprint(io -> TOML.print(io, merge(fields, tomlvalues(affinity)); sorted=true))
    "Regular: $(modeldescription(settings.model))\nFast: $fastlabel\nTool results: $results\nTheme: $(themelabel(palette(settings)))\nSkills: $(join(settings.skills.selected, ", "))\n\n$(apppreferences())\n$preferences"
end

terminalsettings(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = hoststate(callback.x).agent.settings
terminalplugins(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = hoststate(callback.x).agent.plugins

function appterminal(host; launch=nothing, options...)
    agent = hoststate(host).agent
    requireplugins(agent.plugins, (:terminal, :keybindings))
    bindings = agent.plugins.keybindings(agent.settings.keys)
    initial = terminalview(activesession(host))
    describe = call -> describecall(hoststate(host).agent, call)
    settings = websettings(get(agent.settings, :web, (;)))
    web = settings.enabled && haskey(agent.plugins, :web) && agent.plugins.terminal === launchterminal ? (; web=TerminalWeb(announce -> startweb(host, settings.port, announce))) : (;)
    something(launch, agent.plugins.terminal)(Base.Fix1(submit, host), initial; bindings, events=host.events, describe, web..., options...)
end

appintro(load, settings) = Intro(() -> appterminal(load(); launch=Terminal), settings)

function appterminal(; path=apppreferences(), options...)
    saved = loadapppreferences(path)
    intro = introsettings(get(saved, :intro, (;)))
    load = () -> apphost(; path, saved)
    intro.enabled ? terminalapp(appintro(load, intro); options...) : appterminal(load(); options...)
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

function appweb(harness=apphost(; directory=joinpath(pwd(), ".juliaforever", "web")); port=8080, output=stdout)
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
    elseif !isempty(ARGS) && first(ARGS) == "web" && length(ARGS) <= 2
        port = tryparse(Int, get(ARGS, 2, "8080"))
        if port === nothing || !(0 <= port <= 65535)
            println(stderr, "Usage: jf web [PORT] (0–65535, default 8080; 0 picks a free port)")
            return 2
        end
        # Match Julia's script behavior in the compiled launcher: an idle
        # server can otherwise leave Ctrl+C pending on the waiting task.
        Base.exit_on_sigint(true)
        server = appweb(; port)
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
