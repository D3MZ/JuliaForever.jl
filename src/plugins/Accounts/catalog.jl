const ACCOUNT_PATH = joinpath(@__DIR__, "accounts.toml")
Base.include_dependency(ACCOUNT_PATH)
const ACCOUNT_SETTINGS = loadsettings(ACCOUNT_PATH)

struct Account
    id::Symbol
    name::String
    plan::String
    login::Symbol
    wire::Symbol
    endpoint::String
    environment::String
    catalog::String
    keys::String
end

function Account(row)
    id = Symbol(row.id)
    route = id in (:codex, :chatgpt) ? row : get(PROVIDERS, id, row)
    Account(id, row.name, get(row, :plan, ""), Symbol(get(row, :login, "key")), Symbol(get(row, :wire, row.id)),
        get(route, :endpoint, ""), get(route, :environment, ""), get(row, :catalog, ""), get(row, :keys, ""))
end

const ACCOUNT_LIST = Account[Account(row) for row in ACCOUNT_SETTINGS.accounts]
const ACCOUNTS = Dict(account.id => account for account in ACCOUNT_LIST)
const Copilot = Val{Symbol("github-copilot")}
const Ultra = Val{Symbol("google-ai-ultra")}
const OpenCode = Union{Val{:opencode},Val{Symbol("opencode-go")}}
const WorkersAI = Val{Symbol("cloudflare-workers-ai")}
const Gateway = Val{Symbol("cloudflare-ai-gateway")}
const Interactions = Val{:interactions}

account(::Val{P}) where P = ACCOUNTS[P]
oauth(::Val{P}) where P = ACCOUNT_SETTINGS[P]
