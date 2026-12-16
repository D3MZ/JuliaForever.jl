include("routes.jl")
include("interactions.jl")
include("credentials.jl")
include("google.jl")

struct LoginItem
    name::String
    description::String
    value::String
    checked::Bool
end
LoginItem(name, value, detail="") = LoginItem(name, detail, string(value), false)

@kwdef struct LoginPage
    kind::Symbol
    title::String
    items::Vector{LoginItem} = LoginItem[]
    label::String = ""
    url::String = ""
    code::String = ""
    detail::String = ""
end

struct Login
    id::UUID
    pages::Channel{LoginPage}
    answers::Channel{Pair{Symbol,String}}
    closed::Base.Event
    outcome::RefValue{String}
end

function Login(host, action, argument="")
    login = Login(uuid4(), Channel{LoginPage}(Inf), Channel{Pair{Symbol,String}}(1), Base.Event(), Ref(""))
    task = Threads.@spawn begin
        timer = Timer(_ -> close(login), ACCOUNT_SETTINGS.timeout_seconds)
        try
            accounts!(login, host, action, strip(argument))
            put!(login.pages, LoginPage(; kind=:done, title=login.outcome[]))
        finally
            close(timer)
            close(login)
        end
    end
    bind(login.pages, task)
    login
end

function Base.close(login::Login)
    close(login.answers)
    notify(login.closed)
end
Base.isopen(login::Login) = isopen(login.answers)
Base.take!(login::Login) = take!(login.pages)
Base.put!(login::Login, value) = put!(login.answers, :answer => String(strip(value)))
redirect!(login::Login, url) = put!(login.answers, :redirect => String(strip(url)))
reply(login::Login, kind) = Iterators.take((value for (source, value) in login.answers if source === kind), 1)
Base.show(io::IO, ::Login) = print(io, "Login(<redacted>)")
function ask!(next, login::Login, page)
    put!(login.pages, page)
    foreach(next, reply(login, :answer))
end
finished!(login, text) = login.outcome[] = text

include("oauth.jl")

function needslogin(agent::Agent)
    plugins = agent.plugins
    get(plugins, :provider, nothing) isa Union{Provider,typeof(provider)} && plugins.authentication === authheaders && needslogin(agent.settings)
end

function needslogin(settings)
    auth = settings.authentication
    auth.stored && haskey(ACCOUNTS, auth.protocol) && isnothing(auth.token) && !haskey(ENV, auth.environment) && !hassaved(Val(auth.protocol))
end

function accountitem(account, current)
    route = Val(account.id)
    saved = hassaved(route)
    method = account.login === :key ? "API key" : isempty(account.plan) ? "Sign in" : account.plan
    environment = haskey(ENV, account.environment)
    connected = account.login === :key ? "Key saved" : "Connected"
    description = saved ? connected : environment ? "Environment" : method
    LoginItem(account.name, description, string(account.id), account.id === current && (saved || environment))
end

accounttitle(::Val{:login}) = "Sign in or switch provider"
accounttitle(::Val{:logout}) = "Sign out"
function accounts!(login, host, action, argument)
    if isempty(argument)
        current = settings(host).model.protocol
        items = [accountitem(item, current) for item in ACCOUNT_LIST if action isa Val{:login} || hassaved(Val(item.id))]
        ask!(login, LoginPage(; kind=:options, title=accounttitle(action), items)) do id
            accounts!(login, host, action, id)
        end
    else
        query = lowercase(argument)
        account = only(item for item in ACCOUNT_LIST if query == string(item.id) || query == lowercase(item.name))
        method!(login, host, action, account)
    end
end

function method!(login, host, ::Val{:login}, account)
    route = Val(account.id)
    saved = hassaved(route)
    items = LoginItem[]
    (saved || haskey(ENV, account.environment)) && push!(items, LoginItem("Choose model", :use, saved ? "Connected" : account.environment))
    if account.login !== :key
        plan = isempty(account.plan) ? account.name : account.plan
        push!(items, LoginItem("Sign in with $plan", account.login))
    end
    !isempty(account.environment) && push!(items, LoginItem(saved ? "Replace with API key" : "Enter API key", :key))
    saved && push!(items, LoginItem("Sign out", :logout))
    if isone(length(items))
        connect!(login, host, route, Val(Symbol(only(items).value)))
    else
        ask!(login, LoginPage(; kind=:options, title=account.name, items)) do choice
            connect!(login, host, route, Val(Symbol(only(item.value for item in items if item.value == choice))))
        end
    end
end

function method!(login, host, ::Val{:logout}, account)
    route = Val(account.id)
    items = [LoginItem("Cancel", :cancel), LoginItem("Sign out", :logout, route isa Codex ? "Codex CLI" : "This device")]
    ask!(login, LoginPage(; kind=:options, title=account.name, items)) do answer
        if answer == "logout" && hassaved(route)
            forgetaccount(route)
            accountchanged!(host, account.id)
            finished!(login, "Signed out of $(account.name)")
        end
    end
end
connect!(login, host, route, ::Val{:logout}) = method!(login, host, Val(:logout), account(route))

keyfields(route) = ()
keyfields(::WorkersAI) = ("account" => "Account ID",)
keyfields(::Gateway) = (keyfields(WorkersAI())..., "gateway" => "Gateway ID")
connect!(login, host, route, ::Val{:key}) = keyform!(login, host, route, keyfields(route), Dict{String,String}())
function keyform!(login, host, route, fields, values)
    name, label = first(fields)
    ask!(login, LoginPage(; kind=:text, title=account(route).name, label)) do value
        values[name] = value
        keyform!(login, host, route, Base.tail(fields), values)
    end
end
function keyform!(login, host, route, ::Tuple{}, values)
    provider = account(route)
    ask!(login, LoginPage(; kind=:key, title=provider.name, label="API key", url=provider.keys)) do value
        connected!(login, host, route, Access(value, values))
    end
end

accountchanged!(host, protocol) = publishhost!(host, Notice(hoststate(host).active, :provider, :provider, protocol))

function connected!(login, host, route, key)
    if isopen(login)
        saveaccount(route, key)
        accountchanged!(host, account(route).id)
        connect!(login, host, route, Val(:use))
    end
end

function connect!(login, host, route, ::Val{:use})
    agent = hoststate(host).agent
    provider = account(route)
    protocol = provider.id
    model = Model(; protocol)
    profile = merge(agent.settings, (; model, authentication=Authentication(; protocol)))
    catalogue = modelcatalogue(route, (; agent.plugins, settings=profile))
    current = agent.settings.model
    items = [LoginItem(id, "", id, current.protocol == protocol && current.model == id) for id in modelids(catalogue) if ismodelid(id)]
    ask!(login, LoginPage(; kind=:models, title="Model · $(provider.name)", items)) do id
        selected = only(name for name in (id,) if ismodelid(name))
        activate!(host, provider, selected)
        finished!(login, "$(provider.name) · $selected")
    end
end

function activate!(host::Host, account::Account, id)
    lock(host.state) do value
        state = value[]
        agent = state.agent
        protocol = account.id
        saved = preferences(host.savepreferences, agent.settings)
        prior = get(get(saved, :models, (;)), protocol, (;))
        selection = merge(DEFAULTS.model, get(DEFAULTS.app.models, protocol, (;)), prior)
        thinking = selection.model == id ? selection.thinking : ""
        patch = (; active_provider=string(protocol), model=(; model=id, thinking))
        fast = merge(DEFAULTS.fast, get(DEFAULTS.app.fastmodels, protocol, (;)), get(get(saved, :fastmodels, (;)), protocol, (;)))
        model = Model(; prior..., protocol, model=id, thinking, endpoint=defaultendpoint(Val(protocol)))
        profile = merge(agent.settings, (; model, fast, authentication=Authentication(; protocol)))
        host.savepreferences(protocol, patch)
        value[] = merge(state, (; agent=Agent(agent.plugins, profile; scheduler=agent.scheduler)))
        accountchanged!(host, protocol)
    end
end
