struct Access
    token::String
    refresh::String
    expires::typeof(time())
    fields::Dict{String,String}
end
Access(token, refresh, expires) = Access(token, refresh, expires, Dict{String,String}())
Access(token, fields::Dict) = Access(token, "", Inf, fields)
Base.show(io::IO, ::Access) = print(io, "Access(<redacted>)")

accountpath(route) = joinpath(dirname(chatgptauthpath()), "accounts", "$(account(route).id).toml")
accountpath(::ChatGPT) = chatgptauthpath()
accountpath(::Codex) = joinpath(get(ENV, "CODEX_HOME", joinpath(homedir(), ".codex")), "auth.json")
hassaved(route::Val{P}) where P = haskey(ACCOUNTS, P) && isfile(accountpath(route))

function saveaccess(path, key)
    atomicwrite(path) do io
        TOML.print(io, Dict("access" => key.token, "refresh" => key.refresh, "expires" => key.expires, "fields" => key.fields))
    end
    key
end

function access(route)
    path = accountpath(route)
    lockcredential(path) do
        saved = TOML.parsefile(path)
        key = Access(saved["access"], saved["refresh"], saved["expires"], saved["fields"])
        key.expires <= time() + ACCOUNT_SETTINGS.refresh_margin_seconds ? saveaccess(path, renew(route, key)) : key
    end
end

saveaccount(route, key) = lockcredential(() -> saveaccess(accountpath(route), key), accountpath(route))
saveaccount(::ChatGPT, key) = lockcredential(() -> savechatgptcredential(chatgptauthpath(), key), chatgptauthpath())
forgetaccount(route) = lockcredential(() -> rm(accountpath(route)), accountpath(route))
forgetaccount(::Codex) = withcodex(process -> codexrpc(process, 2, "account/logout", (;)))

authheaders(route, key::Access) = authheaders(route, key.token)
authheaders(route, token::String) = bearerheaders(token)
function authheaders(route::Anthropic, key::Access)
    isempty(key.refresh) ? authheaders(route, key.token) : (bearerheaders(key.token)..., "anthropic-version" => "2023-06-01", "x-app" => "cli", "anthropic-beta" => "claude-code-20250219,oauth-2025-04-20")
end
function authheaders(route::Copilot, token::String)
    (bearerheaders(token)..., (string(name) => value for (name, value) in pairs(oauth(route).headers))...)
end

authheaders(::Gateway, key::Access) = (bearerheaders(key.token)..., "cf-aig-gateway-id" => key.fields["gateway"])
authheaders(::Gateway, token::String) = (bearerheaders(token)..., "cf-aig-gateway-id" => ENV["CLOUDFLARE_GATEWAY_ID"])
function apiendpoint(route::Union{WorkersAI,Gateway}, wire, model, headers)
    id = hassaved(route) ? access(route).fields["account"] : ENV["CLOUDFLARE_ACCOUNT_ID"]
    replace(model.endpoint, "{account}" => HTTP.escapeuri(id))
end

function exchange(url, fields; headers=(), form=true, options...)
    mime = form ? "application/x-www-form-urlencoded" : "application/json"
    body = form ? HTTP.escapeuri(fields) : JSON.json(fields)
    HTTP.post(url; headers=["Content-Type" => mime, "Accept" => "application/json", headers...], body,
        cookies=false, retry=false, redirect=false, request_timeout=DEFAULTS.responses.read_idle_timeout_seconds, options...)
end

function grant(route, fields)
    config = oauth(route)
    response = exchange(config.token, (; config.client_id, fields...); form=!(route isa Anthropic))
    JSON.parse(response.body)
end

function renew(route, key)
    data = grant(route, (; grant_type="refresh_token", refresh_token=key.refresh))
    Access(data["access_token"], get(data, "refresh_token", key.refresh), time() + data["expires_in"])
end

function mint(route::Copilot, identity)
    response = HTTP.get(oauth(route).exchange; headers=["Accept" => "application/json", authheaders(route, identity)...], cookies=false, retry=false, redirect=false)
    data = JSON.parse(response.body)
    Access(data["token"], identity, data["expires_at"])
end
function mint(route::Val{:meta}, identity)
    config = oauth(route)
    response = exchange(config.exchange, (;); headers=(bearerheaders(identity)..., "x-api-version" => "1.0.0"), form=false)
    Access(JSON.parse(response.body)["api_key"], identity, time() + config.key_lifetime_seconds)
end
renew(route::Union{Copilot,Val{:meta}}, key) = mint(route, key.refresh)

tokens(route::Union{Copilot,Val{:meta}}, data) = mint(route, data["access_token"])
tokens(route, data) = Access(data["access_token"], data["refresh_token"], time() + data["expires_in"])
