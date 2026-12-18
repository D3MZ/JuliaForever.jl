const APP_VERSION = let project = pkgdir(@__MODULE__, "Project.toml")
    Base.include_dependency(project)
    TOML.parsefile(project)["version"]
end

function appbinary()
    file = joinpath(Sys.BINDIR, Sys.iswindows() ? "juliaforever.exe" : "juliaforever")
    isfile(file) ? file : nothing
end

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

preferences(save, settings) = settings
preferences(save::Fix1{typeof(saveapppreferences)}, settings) = loadpreferences(save.x)

function appagent(; registry=PluginRegistry(), env=ENV, path=apppreferences(env), saved=loadpreferences(path), root=pwd(), namespace="", directory=joinpath(projectstorage(root, env, saved), namespace),
                  plugins=merge(baseplugins(; root, directory), (; logging=RunLog(joinpath(directory, "events.jsonl")))))
    overrides = environmentsettings(env)
    globalmodel = get(saved, :model, (;))
    protocol = Symbol(get(overrides.model, :protocol, get(saved, :active_provider, get(globalmodel, :protocol, DEFAULTS.app.protocol))))
    defaults = mergesettings(basesettings(env), (model=get(DEFAULTS.app.models, protocol, (;)), fast=get(DEFAULTS.app.fastmodels, protocol, (;))))
    globalmodel = Symbol(get(globalmodel, :protocol, protocol)) === protocol ? globalmodel : (;)
    model = mergesettings(merge(globalmodel, (; protocol)), get(get(saved, :models, (;)), protocol, (;)))
    selected = get(overrides.model, :model, get(model, :model, defaults.model.model))
    thinking = selected == defaults.model.model ? defaults.model.thinking : DEFAULTS.model.thinking
    defaults = merge(defaults, (; model=merge(defaults.model, (; thinking))))
    fast = mergesettings(get(saved, :fast, (;)), get(get(saved, :fastmodels, (;)), protocol, (;)))
    web = get(saved, :web, (;))
    web = merge((; enabled=get(get(saved, :pairing, (;)), :enabled, DEFAULTS.web.enabled)), web)
    # File-backed hosts read these tables on provider changes, not on every agent specialization.
    shared = path === nothing ? saved : Base.structdiff(saved, NamedTuple{(:active_provider, :models, :fastmodels, :pairing)})
    profile = merge(shared, (; model, fast, web))
    values = plugins.settings((; defaults, profile, overrides))
    cloudflare = CloudflareSettings(; values.cloudflare...)
    pluginbase = path === nothing ? root : dirname(abspath(path))
    composeagent(merge(cloudflareplugins(cloudflare, env), plugins), merge(values, (; cloudflare)); env, root, directory, pluginbase, registry)
end

function apphost(; env=ENV, path=apppreferences(env), session=:main, repair=haskey(env, "JF_REPAIR") ? nothing : true, options...)
    save = path === nothing ? lastargument : Fix1(saveapppreferences, abspath(path))
    registry = PluginRegistry()
    agent = appagent(; path, env, registry, options...)
    service = repair === true ? appservice(agent.settings.performance, path, env) : repair
    Host(agent; session=Session(agent.journal, session), registry, savepreferences=save, repair=service)
end

lastargument(arguments...) = last(arguments)

function modeldescription(model)
    route = model.protocol === :chatgpt ? :openai : model.protocol
    mode = subscription(model) ? " sub" : ""
    effort = supportsreasoning(model) && !isempty(model.thinking) ? " • $(model.thinking)" : ""
    "($route$mode) $(model.model)$effort"
end

websettings(options) = WebSettings(; options...)
websettings(settings::WebSettings) = settings

settingsfields(settings) = NamedTuple{fieldnames(typeof(settings))}(ntuple(index -> getfield(settings, index), fieldcount(typeof(settings))))

function settingsdescription(settings)
    fast = fastsettings(settings)
    fastlabel = fastenabled(settings) ? "$(fast.model) • $(thinkingcaption(fast.thinking))" : "Off"
    bytes = resultbudget(settings)
    results = bytes === nothing ? "unlimited inline" : "up to $bytes bytes inline"
    sections = (:storage, :web, :cloudflare, :read, :shell, :limits, :intro, :responses, :web_search, :pricing, :model_catalogue, :terminal, :performance, :codex, :live_voice, :controls, :automations, :keychain, :mesh)
    fields = (; (name => settingsfields(get(settings, name, get(DEFAULTS, name, (;)))) for name in sections)...)
    model = settings.model
    fields = merge(fields, (model=(; protocol=string(model.protocol), model.endpoint, model.cache_affinity),
        authentication=(; settings.authentication.environment)))
    preferences = sprint(io -> TOML.print(io, tomlvalues(fields); sorted=true))
    "Regular: $(modeldescription(settings.model))\nFast: $fastlabel\nTool results: $results\nTheme: $(themelabel(palette(settings)))\nSkills: $(join(settings.skills.selected, ", "))\n\n$(apppreferences())\n$preferences"
end

function startweb(harness, port, announce)
    plugins = hoststate(harness).agent.plugins
    if plugins.web === serveweb
        web = settings(harness).web
        publisher = isempty(web.https_origin) ? get(plugins, :cloudflare, nothing) : WebProxy(web.https_origin, web.proxy_port)
        serveweb(harness; port, publisher, announce)
    else
        server = serveweb(harness; host="127.0.0.1", port)
        announce(Val(:local), WebLink(weburl(server)))
        server
    end
end

function announceweb(output, ::Val{:local}, link)
    println(output, "Open on this device: ", link.url, " (Ctrl+C to stop).")
    flush(output)
    link
end

function announceweb(output, ::Val{:remote}, publication::WebPublication)
    link = publication.link
    println(output, link === nothing ? publication.status : "Pair another device (one use): $(link.url)")
    flush(output)
    publication
end

function appweb(harness=apphost(; namespace="web"); port=settings(harness).web.standalone_port, output=stdout)
    startweb(harness, port, Fix1(announceweb, output))
end

const APP_USAGE = "Usage: jf [web [PORT] | repair [--once | --status] | mesh CONFIG | keychain add NAME METHOD HTTPS_URL | keychain remove NAME | login | logout | --help | --version | --settings]\n`jf login`: sign in. `jf web`: browser. `jf repair`: poll incidents, JF reports and labeled issues. `jf repair --status`: show repair progress. `jf mesh CONFIG`: peer daemon. No arguments: terminal."

function appauth(operation, success; output=stdout)::Cint
    operation()
    println(output, success)
    0
end

function applogin(; output=stdout, options...)
    appauth("Signed in with ChatGPT for jf."; output) do
        chatgptlogin(; options..., notify=url -> begin
            println(output, "Open in your browser to sign in with ChatGPT:\n\n", url, "\n\nWaiting (Ctrl-C cancels)…")
            flush(output)
            url
        end)
    end
end

function appprint(text)
    println(text)
    0
end

appcommand(::Val{Symbol("--version")}, ::Tuple{}) = appprint(APP_VERSION)
appcommand(::Val{Symbol("--settings")}, ::Tuple{}) = appprint(settingsdescription(appagent().settings))
appcommand(::Val{:login}, ::Tuple{}) = applogin()
appcommand(::Val{:logout}, ::Tuple{}) = appauth(chatgptlogout, "Removed jf's local ChatGPT sign-in.")
appcommand(::Union{Val{Symbol("--help")},Val{Symbol("-h")}}, ::Tuple{}) = appprint(join((APP_USAGE, CLI_USAGE), "\n"))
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
appcommand(::Val{:web}, arguments::Tuple{AbstractString}) = appwebport(parse(UInt16, only(arguments)))

function appwebport(port=missing)
    Base.exit_on_sigint(false)
    server = ismissing(port) ? appweb() : appweb(; port=Int(port))
    atexit(() -> stopweb(server))
    # Let a worker request normal process exit while the main task waits for HTTP.
    interrupt = Base.SignalCondition(Base.SIGINT)
    Threads.@spawn begin
        wait(interrupt)
        exit()
    end
    Base.disable_sigint() do
        wait(server)
    end
    0
end

function appcommand()
    appterminal()
    0
end

appcommand(name::AbstractString, arguments...) = appcommand(Val(Symbol(name)), arguments)
(@main)(arguments) = appcommand(arguments...)
julia_main()::Cint = main(ARGS)
