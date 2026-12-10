using FileWatching.Pidfile: mkpidlock
using Random: RandomDevice
using SHA: sha256

const CHATGPT_AUTHORIZE_URL = "https://auth.openai.com/api/accounts/authorize"
const CHATGPT_TOKEN_URL = "https://auth.openai.com/api/accounts/oauth/token"
const CHATGPT_RESOURCE = defaultendpoint(Val(:openai))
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

chatgptauthpath(env=ENV) = joinpath(get(env, "XDG_STATE_HOME", joinpath(homedir(), ".local", "state")), "jf", "chatgpt.toml")

function authoperation(operation, message)
    try
        operation()
    catch error
        error isa Union{InterruptException,ChatGPTAuthError} && rethrow()
        throw(ChatGPTAuthError(message))
    end
end

function lockchatgpt(operation, path)
    mkpath(dirname(path); mode=0o700)
    mkpidlock(operation, path * ".lock"; stale_age=60)
end

function chatgptdevice(path)
    lockchatgpt(path) do
        devicepath = path * ".device"
        if isfile(devicepath)
            UUID(strip(read(devicepath, String)))
        else
            device = uuid4()
            atomicwrite(io -> println(io, device), devicepath)
            device
        end
    end
end

usablebearer(token) = token isa AbstractString && !isempty(token) && !startswith(token, "sk-") && all(c -> '!' <= c <= '~', token)

function readchatgptcredential(path)
    isfile(path) || throw(ChatGPTAuthError("Run `jf login` for ChatGPT subscription access. API keys are not used."))
    fields = TOML.parsefile(path)
    credential = ChatGPTCredential(fields["access"], fields["refresh"], fields["client_id"], fields["expires_at"])
    usablebearer(credential.access) && !isempty(credential.refresh) && !isempty(credential.client_id) && isfinite(credential.expires_at) ||
        throw(ChatGPTAuthError("Invalid ChatGPT credentials. Run `jf login` again."))
    credential
end

function savechatgptcredential(path, credential)
    (; access, refresh, client_id, expires_at) = credential
    atomicwrite(path) do io
        TOML.print(io, Dict("access" => access, "refresh" => refresh, "client_id" => client_id, "expires_at" => expires_at))
    end
    credential
end

function chatgpttokens(client_id, grant; post=HTTP.post)
    response = authoperation("OpenAI connection failed. Check your connection and retry.") do
        post(CHATGPT_TOKEN_URL; headers=["Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/json"],
            body=HTTP.escapeuri((; client_id, resource=CHATGPT_RESOURCE, grant...)),
            cookies=false, retry=false, redirect=false, status_exception=false, connect_timeout=5, request_timeout=15)
    end
    if response.status in (400, 401, 403)
        throw(ChatGPTAuthError("ChatGPT authorization rejected. Run `jf login` again."))
    elseif response.status != 200
        throw(ChatGPTAuthError("ChatGPT token request failed (HTTP $(response.status)). Retry later."))
    end
    authoperation("Invalid ChatGPT token response. Run `jf login` again.") do
        token = JSON.parse(String(response.body))
        access_token, refresh_token, expires_in, scope = (token[key] for key in ("access_token", "refresh_token", "expires_in", "scope"))
        usablebearer(access_token) && refresh_token isa String && !isempty(strip(refresh_token)) || error("Invalid token")
        expires_in isa Real && !(expires_in isa Bool) && isfinite(expires_in) && expires_in > 0 || error("Invalid expiry")
        CHATGPT_DIRECT_SCOPE in split(scope) || throw(ChatGPTAuthError("ChatGPT subscription access denied. Run `jf login` again."))
        if grant.grant_type == "authorization_code"
            id_token = get(token, "id_token", nothing)
            id_token isa String && !isempty(strip(id_token)) || error("Missing ID token")
        end
        ChatGPTCredential(access_token, refresh_token, client_id, time() + expires_in)
    end
end

function refreshchatgpt(path, current, rejected, post)
    if current.expires_at <= time() + CHATGPT_REFRESH_MARGIN || current.access == rejected
        fresh = chatgpttokens(current.client_id, (grant_type="refresh_token", refresh_token=current.refresh); post)
        savechatgptcredential(path, fresh)
    else
        current
    end
end

function chatgptcredential(path=chatgptauthpath(); rejected=nothing, post=HTTP.post)
    authoperation("ChatGPT credentials unreadable. Check file permissions or run `jf login` again.") do
        current = readchatgptcredential(path)
        if current.expires_at <= time() + CHATGPT_REFRESH_MARGIN || current.access == rejected
            lockchatgpt(path) do
                refreshchatgpt(path, readchatgptcredential(path), rejected, post)
            end
        else
            current
        end
    end
end

base64url(bytes) = rstrip(replace(base64encode(bytes), '+' => '-', '/' => '_'), '=')
oauthrandom() = base64url(rand(RandomDevice(), UInt8, 32))
chatgptredirect(port) = "http://127.0.0.1:$port$CHATGPT_CALLBACK_PATH"

function chatgptauthorize(device, verifier, state, nonce, redirect_uri)
    query = HTTP.escapeuri((client_id="dynamic_agent_client", agent_name_hint="Julia Forever", ext_agent_host_id="urn:uuid:$device",
        response_type="code", redirect_uri, resource=CHATGPT_RESOURCE, scope=CHATGPT_SCOPES, state,
        code_challenge=base64url(sha256(verifier)), code_challenge_method="S256", nonce))
    "$CHATGPT_AUTHORIZE_URL?$query"
end

function callbackauthorization(request, state)
    target = HTTP.URI(request.target)
    query = HTTP.queryparams(target.query)
    denied = haskey(query, "error")
    code, client_id = get(query, "code", ""), strip(get(query, "client_id", ""))
    if target.path != CHATGPT_CALLBACK_PATH
        HTTP.Response(404, "Not found.")
    elseif request.method != "GET"
        HTTP.Response(405, "Method not allowed.")
    elseif get(query, "state", "") != state
        HTTP.Response(400, "Invalid sign-in state.")
    elseif !denied && (isempty(code) || isempty(client_id))
        HTTP.Response(400, "Incomplete sign-in callback.")
    else
        (; denied, code, client_id=String(client_id))
    end
end

receiveauthorization(result, received, response::HTTP.Response) = response
function receiveauthorization(result, received, authorization::NamedTuple)
    if Threads.atomic_cas!(received, false, true)
        HTTP.Response(409, "Sign-in was already received.")
    else
        put!(result, authorization)
        denied = authorization.denied
        HTTP.Response(denied ? 400 : 200; headers=["Content-Type" => "text/plain; charset=utf-8", "Cache-Control" => "no-store"],
            body=denied ? "ChatGPT sign-in was not completed." : "Authorized. Return to jf to finish signing in.")
    end
end

function chatgptcallback(state)
    result = Channel{NamedTuple{(:denied, :code, :client_id),Tuple{Bool,String,String}}}(1)
    received = Threads.Atomic{Bool}(false)
    handler = request -> receiveauthorization(result, received, callbackauthorization(request, state))
    (; handler, result)
end

function chatgptlogin(path=chatgptauthpath(); notify, post=HTTP.post, port=CHATGPT_CALLBACK_PORT, timeout=300)
    device = authoperation(() -> chatgptdevice(path), "ChatGPT sign-in initialization failed. Check state directory permissions.")
    verifier, state, nonce = oauthrandom(), oauthrandom(), oauthrandom()
    (; handler, result) = chatgptcallback(state)
    server = authoperation("Cannot listen on 127.0.0.1:$port. Close other OpenAI logins and retry.") do
        HTTP.serve!(handler, "127.0.0.1", port; read_timeout=5, write_timeout=5)
    end
    redirect_uri = chatgptredirect(HTTP.port(server))
    authorization = try
        notify(chatgptauthorize(device, verifier, state, nonce, redirect_uri))
        timedwait(() -> isready(result), timeout; pollint=0.05) === :ok || throw(ChatGPTAuthError("ChatGPT sign-in timed out. Run `jf login` again."))

        fetch(result)
    finally
        isready(result) ? close(server) : HTTP.forceclose(server)
    end
    authorization.denied && throw(ChatGPTAuthError("ChatGPT sign-in incomplete. Run `jf login` again."))
    authoperation("ChatGPT credentials not saved. Check state directory permissions and run `jf login` again.") do
        lockchatgpt(path) do
            (; code, client_id) = authorization
            credential = chatgpttokens(client_id, (grant_type="authorization_code", code, code_verifier=verifier, redirect_uri); post)
            savechatgptcredential(path, credential)
        end
    end
end

function chatgptlogout(path=chatgptauthpath())
    authoperation("ChatGPT credentials not removed. Check state directory permissions.") do
        isdir(dirname(path)) && lockchatgpt(() -> rm(path; force=true), path)
        path
    end
end
