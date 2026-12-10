# OpenAI's direct ChatGPT grant is separate from Codex CLI sign-in.
const CHATGPT_AUTHORIZE_URL = "https://auth.openai.com/api/accounts/authorize"
const CHATGPT_TOKEN_URL = "https://auth.openai.com/api/accounts/oauth/token"
const CHATGPT_RESOURCE = "https://api.openai.com/v1"
const CHATGPT_CALLBACK_PATH = "/auth/callback"
const CHATGPT_CALLBACK_PORT = 1455
const CHATGPT_DIRECT_SCOPE = "chatgpt.tokens.use.direct"
const CHATGPT_SCOPES = "openid profile email offline_access resource.invoke $CHATGPT_DIRECT_SCOPE"
const CHATGPT_REFRESH_MARGIN = 5 * 60

struct ChatGPTAuthError <: Exception
    message::String
end
Base.showerror(io::IO, error::ChatGPTAuthError) = print(io, error.message)

struct ChatGPTCredential
    access::String
    refresh::String
    client_id::String
    expires_at::Float64
end
Base.show(io::IO, ::ChatGPTCredential) = print(io, "ChatGPTCredential(<redacted>)")
include("owner.jl")

chatgptauthpath(env=ENV) = joinpath(get(env, "XDG_STATE_HOME", joinpath(homedir(), ".local", "state")), "jf", "chatgpt.toml")

function authoperation(operation, message)
    try
        operation()
    catch error
        error isa Union{InterruptException,ChatGPTAuthError} && rethrow()
        throw(ChatGPTAuthError(message))
    end
end

function writeauthfile(writecontents, path; publish=Base.Filesystem.rename)
    mktemp(dirname(path)) do temporary, io
        chmod(temporary, 0o600)
        writecontents(io)
        close(io)
        publish(temporary, path)
    end
end

chatgptdevice(path) = UUID(authrequest(path, (; operation="device")))
function authcommand(path, ::Val{:device}, message, post)
    devicepath = path * ".device"
    isfile(devicepath) && return strip(read(devicepath, String))
    device = string(uuid4())
    writeauthfile(io -> println(io, device), devicepath)
    device
end

function usablebearer(token)
    token isa AbstractString && !isempty(token) && !startswith(token, "sk-") && all(c -> '!' <= c <= '~', token)
end

function readchatgptcredential(path)
    isfile(path) || throw(ChatGPTAuthError("Run `jf login` to sign in with ChatGPT. Subscription mode will not fall back to an API key."))
    fields = TOML.parsefile(path)
    credential = ChatGPTCredential(fields["access"], fields["refresh"], fields["client_id"], fields["expires_at"])
    usablebearer(credential.access) && !isempty(credential.refresh) && !isempty(credential.client_id) && isfinite(credential.expires_at) ||
        throw(ChatGPTAuthError("Invalid ChatGPT credentials. Run `jf login` to sign in again."))
    credential
end

function savechatgptcredential(path, credential)
    (; access, refresh, client_id, expires_at) = credential
    writeauthfile(path) do io
        TOML.print(io, Dict("access" => access, "refresh" => refresh, "client_id" => client_id, "expires_at" => expires_at))
    end
end

function chatgpttokens(client_id, grant; post=HTTP.post)
    response = authoperation("Could not reach OpenAI to obtain ChatGPT credentials. Check your connection and retry.") do
        post(CHATGPT_TOKEN_URL; headers=["Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/json"],
            body=HTTP.escapeuri((; client_id, resource=CHATGPT_RESOURCE, grant...)),
            cookies=false, retry=false, redirect=false, status_exception=false, connect_timeout=5, request_timeout=15)
    end
    if response.status in (400, 401, 403)
        throw(ChatGPTAuthError("OpenAI rejected the ChatGPT authorization. Run `jf login` to sign in again."))
    elseif response.status != 200
        throw(ChatGPTAuthError("OpenAI could not issue ChatGPT credentials (HTTP $(response.status)). Try again later."))
    end
    authoperation("OpenAI returned an invalid ChatGPT token response. Run `jf login` to try again.") do
        token = JSON.parse(String(response.body))
        access_token, refresh_token, expires_in, scope = (token[key] for key in ("access_token", "refresh_token", "expires_in", "scope"))
        usablebearer(access_token) && refresh_token isa String && !isempty(strip(refresh_token)) || error("Invalid token")
        expires_in isa Real && !(expires_in isa Bool) && isfinite(expires_in) && expires_in > 0 || error("Invalid expiry")
        CHATGPT_DIRECT_SCOPE in split(scope) || throw(ChatGPTAuthError("OpenAI did not grant ChatGPT subscription access. Run `jf login` to try again."))
        if grant.grant_type == "authorization_code"
            id_token = get(token, "id_token", nothing)
            id_token isa String && !isempty(strip(id_token)) || error("Missing ID token")
        end
        ChatGPTCredential(access_token, refresh_token, client_id, time() + expires_in)
    end
end

needsrefresh(credential, rejected) = credential.expires_at <= time() + CHATGPT_REFRESH_MARGIN || credential.access == rejected

function chatgptcredential(path=chatgptauthpath(); rejected=nothing, post=HTTP.post)
    authoperation("Could not access jf's ChatGPT credentials. Check file permissions or run `jf login` again.") do
        current = readchatgptcredential(path)
        needsrefresh(current, rejected) || return current
        credential = authrequest(path, (; operation="credential", rejected); post)
        ChatGPTCredential(credential.access, credential.refresh, credential.client_id, credential.expires_at)
    end
end

function authcommand(path, ::Val{:credential}, message, post)
    current = readchatgptcredential(path)
    if needsrefresh(current, message.rejected)
        current = chatgpttokens(current.client_id, (grant_type="refresh_token", refresh_token=current.refresh); post)
        savechatgptcredential(path, current)
    end
    (; current.access, current.refresh, current.client_id, current.expires_at)
end

function authcommand(path, ::Val{:exchange}, message, post)
    savechatgptcredential(path, chatgpttokens(message.client_id, message.grant; post))
end
authcommand(path, ::Val{:logout}, message, post) = rm(path; force=true)

base64url(bytes) = rstrip(replace(base64encode(bytes), '+' => '-', '/' => '_'), '=')
oauthrandom() = base64url(rand(RandomDevice(), UInt8, 32))
chatgptredirect(port) = "http://127.0.0.1:$port$CHATGPT_CALLBACK_PATH"

function chatgptauthorize(device, verifier, state, nonce, redirect_uri)
    query = HTTP.escapeuri((client_id="dynamic_agent_client", agent_name_hint="Julia Forever", ext_agent_host_id="urn:uuid:$device",
        response_type="code", redirect_uri, resource=CHATGPT_RESOURCE, scope=CHATGPT_SCOPES, state,
        code_challenge=base64url(sha256(verifier)), code_challenge_method="S256", nonce))
    "$CHATGPT_AUTHORIZE_URL?$query"
end

function chatgptcallback(state)
    # Only a callback with the matching state can finish login; unrelated browser
    # requests do not consume it. The first valid result wins.
    result = Channel{Union{Nothing,NamedTuple{(:code, :client_id),Tuple{String,String}}}}(1)
    replies = Mailbox(result)
    function handler(message)
        target = HTTP.URI(message.target)
        target.path == CHATGPT_CALLBACK_PATH || return HTTP.Response(404, "Not found.")
        message.method == "GET" || return HTTP.Response(405, "Method not allowed.")
        query = HTTP.queryparams(target.query)
        get(query, "state", "") == state || return HTTP.Response(400, "Invalid sign-in state.")
        denied = haskey(query, "error")
        code, client_id = get(query, "code", ""), strip(get(query, "client_id", ""))
        denied || (!isempty(code) && !isempty(client_id)) || return HTTP.Response(400, "Incomplete sign-in callback.")
        request(replies) do result
            isready(result) && return HTTP.Response(409, "Sign-in was already received.")
            put!(result, denied ? nothing : (; code, client_id=String(client_id)))
            HTTP.Response(denied ? 400 : 200; headers=["Content-Type" => "text/plain; charset=utf-8", "Cache-Control" => "no-store"],
                body=denied ? "ChatGPT sign-in was not completed." : "ChatGPT returned authorization. Return to jf to finish signing in.")
        end
    end
    (; handler, result)
end

function chatgptlogin(path=chatgptauthpath(); notify, post=HTTP.post, port=CHATGPT_CALLBACK_PORT, timeout=300)
    device = authoperation(() -> chatgptdevice(path), "Could not initialize jf's ChatGPT sign-in. Check state directory permissions.")
    verifier, state, nonce = oauthrandom(), oauthrandom(), oauthrandom()
    (; handler, result) = chatgptcallback(state)
    server = authoperation("Could not listen on 127.0.0.1:$port. Close any other pending OpenAI login and try again.") do
        HTTP.serve!(handler, "127.0.0.1", port; read_timeout=5, write_timeout=5)
    end
    redirect_uri = chatgptredirect(HTTP.port(server))
    authorization = try
        notify(chatgptauthorize(device, verifier, state, nonce, redirect_uri))
        timedwait(() -> isready(result), timeout; pollint=0.05) === :ok || throw(ChatGPTAuthError("ChatGPT sign-in timed out. Run `jf login` to try again."))
        # Leave the result in the channel until shutdown, so repeated callbacks
        # cannot replace it and the first browser response can finish sending.
        fetch(result)
    finally
        isready(result) ? close(server) : HTTP.forceclose(server)
    end
    authorization === nothing && throw(ChatGPTAuthError("ChatGPT sign-in was not completed. Run `jf login` to try again."))
    authoperation("Could not save jf's ChatGPT credentials. Check state directory permissions and run `jf login` again.") do
        (; code, client_id) = authorization
        authrequest(path, (; operation="exchange", client_id, grant=(; grant_type="authorization_code", code, code_verifier=verifier, redirect_uri)); post)
    end
    nothing
end

function chatgptlogout(path=chatgptauthpath())
    authoperation("Could not remove jf's ChatGPT credentials. Check state directory permissions.") do
        isdir(dirname(path)) || return nothing
        authrequest(path, (; operation="logout"))
    end
end
