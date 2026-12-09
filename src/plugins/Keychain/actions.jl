using Base64: base64encode
using Logging: NullLogger, with_logger

abstract type CredentialAction end

struct HeaderLogin{Scheme} <: CredentialAction
    url::String
end

struct FormLogin <: CredentialAction
    url::String
    userfield::String
    secretfield::String
    followup::Union{Nothing,String}
end

struct AdminAction <: CredentialAction
    alias::String
    argv::Vector{String}
end

const KeychainAction = Union{HeaderLogin{:basic},HeaderLogin{:bearer},FormLogin,AdminAction}

username(::CredentialAction) = false
username(::Union{HeaderLogin{:basic},FormLogin}) = true
destination(action::HeaderLogin) = action.url
destination(action::FormLogin) = action.followup === nothing ? action.url : action.url * "\nGET " * action.followup
destination(action::AdminAction) = join(repr.(action.argv), ' ')
operation(::HeaderLogin{:basic}) = "HTTPS · Username and password"
operation(::HeaderLogin{:bearer}) = "HTTPS · API key"
operation(::FormLogin) = "HTTPS · Sign in"
operation(::AdminAction) = "Admin command · sudo"
scope(action::HeaderLogin{Scheme}) where Scheme = JSON.json((Scheme, action.url))
scope(action::FormLogin) = JSON.json(("form", action.url, action.userfield, action.secretfield, action.followup))
scope(action::AdminAction) = JSON.json(("sudo", action.argv))

credentialname(name) = name isa AbstractString && occursin(r"\A[A-Za-z0-9][-A-Za-z0-9_.]*\z", name)
function credentialurl(url)
    url isa AbstractString && occursin(r"\Ahttps://[A-Za-z0-9.-]+(?::[0-9]+)?(?:/[!-~]*)?\z", url) && !any(c -> c in ('\\', '#'), url)
end

function credentialaction(::Val{Scheme}, arguments, admin) where Scheme
    url = get(arguments, :target, nothing)
    Scheme in (:basic, :bearer) && credentialurl(url) ? HeaderLogin{Scheme}(url) : nothing
end
function credentialorigin(url)
    uri = HTTP.URI(url)
    (lowercase(uri.host), isempty(uri.port) ? "443" : uri.port)
end

function defaultname(action::Union{HeaderLogin,FormLogin})
    host, port = credentialorigin(action.url)
    port == "443" ? String(host) : "$host:$port"
end
defaultname(action::AdminAction) = action.alias

function credentialaction(::Val{:form}, arguments, admin)
    url, user, secret = get(arguments, :target, nothing), get(arguments, :user_field, nothing), get(arguments, :secret_field, nothing)
    next = get(arguments, :followup_url, nothing)
    valid = credentialurl(url) && credentialname(user) && credentialname(secret) && user != secret
    followup = next === nothing || (valid && credentialurl(next) && credentialorigin(url) == credentialorigin(next))
    valid && followup ? FormLogin(url, user, secret, next) : nothing
end
function credentialaction(::Val{:sudo}, arguments, admin)
    name = get(arguments, :target, nothing)
    argv = credentialname(name) ? get(admin, Symbol(name), ()) : ()
    !isempty(argv) && all(arg -> arg isa AbstractString && all(isprint, arg), argv) && isabspath(first(argv)) ? AdminAction(name, collect(String, argv)) : nothing
end

function https(method, url, headers, body, timeout, jar=nothing)
    # A destination may echo the credential. Do not surface its headers, body, or errors.
    response = HTTP.request(method, url, headers, body; redirect=false, retry=false, cookies=jar !== nothing, cookiejar=jar,
        proxy=HTTP.ProxyConfig(), status_exception=false, decompress=false, response_stream=devnull, request_timeout=timeout)
    Int(response.status)
end

function use(action::HeaderLogin{:bearer}, account, secret, timeout)
    all(c -> '!' <= c <= '~', secret) ? (; http_status=https("GET", action.url, ["Authorization" => "Bearer " * secret], nothing, timeout)) : (; error="A bearer key must contain only visible ASCII without spaces.")
end

function use(action::HeaderLogin{:basic}, account, secret, timeout)
    occursin(':', account) ? (; error="A Basic username cannot contain a colon.") : (; http_status=https("GET", action.url, ["Authorization" => "Basic " * base64encode(account * ":" * secret)], nothing, timeout))
end

function use(action::FormLogin, account, secret, timeout)
    body = HTTP.escapeuri(action.userfield) * "=" * HTTP.escapeuri(account) * "&" * HTTP.escapeuri(action.secretfield) * "=" * HTTP.escapeuri(secret)
    jar = action.followup === nothing ? nothing : HTTP.CookieJar()
    http_status = https("POST", action.url, ["Content-Type" => "application/x-www-form-urlencoded"], body, timeout, jar)
    if action.followup !== nothing && 200 <= http_status < 400
        (; http_status, followup_status=https("GET", action.followup, Pair{String,String}[], nothing, timeout, jar))
    else
        (; http_status)
    end
end

function use(action::AdminAction, account, secret, timeout)
    if any(c -> c in ('\n', '\r', '\0'), secret)
        return (; error="A sudo password must be a single line.")
    end
    # -k prevents the call from creating or relying on a cached sudo ticket.
    command = setenv(Cmd(["/usr/bin/sudo", "-S", "-k", "-p", "", "--", action.argv...]), ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]; dir="/")
    open(pipeline(ignorestatus(command); stdout=devnull, stderr=devnull), "w") do process
        write(process, secret, '\n')
        closewrite(process)
        wait(process)
        (; exitcode=process.exitcode)
    end
end

function usecredential(action, account, secret, timeout)
    # Library errors can carry an HTTP request or other sensitive input.
    with_logger(NullLogger()) do
        try
            use(action, account, secret, timeout)
        catch error
            error isa InterruptException && rethrow()
            (; error="The credential action could not complete.")
        end
    end
end
