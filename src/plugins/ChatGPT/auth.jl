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

struct ChatGPTCredential
    access::String
    refresh::String
    client_id::String
    expires_at::Float64
end
Base.show(io::IO, ::ChatGPTCredential) = print(io, "ChatGPTCredential(<redacted>)")

chatgptauthpath(env=ENV) = joinpath(get(env, "XDG_STATE_HOME", joinpath(homedir(), ".local", "state")), "jf", "chatgpt.toml")

function lockcredential(operation, path)
    mkpath(dirname(path); mode=0o700)
    mkpidlock(operation, path * ".lock"; stale_age=60)
end

function chatgptdevice(path)
    lockcredential(path) do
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

function readchatgptcredential(path)
    fields = TOML.parsefile(path)
    ChatGPTCredential(fields["access"], fields["refresh"], fields["client_id"], fields["expires_at"])
end

function savechatgptcredential(path, credential)
    (; access, refresh, client_id, expires_at) = credential
    atomicwrite(path) do io
        TOML.print(io, Dict("access" => access, "refresh" => refresh, "client_id" => client_id, "expires_at" => expires_at))
    end
    credential
end

function chatgpttokens(client_id, grant; post=HTTP.post)
    response = post(CHATGPT_TOKEN_URL; headers=["Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/json"],
        body=HTTP.escapeuri((; client_id, resource=CHATGPT_RESOURCE, grant...)),
        cookies=false, retry=false, redirect=false, connect_timeout=5, request_timeout=15)
    token = JSON.parse(String(response.body))
    ChatGPTCredential(token["access_token"], token["refresh_token"], client_id, time() + token["expires_in"])
end

function chatgptcredential(path=chatgptauthpath(); post=HTTP.post)
    lockcredential(path) do
        current = readchatgptcredential(path)
        if current.expires_at <= time() + CHATGPT_REFRESH_MARGIN
            grant = (grant_type="refresh_token", refresh_token=current.refresh)
            savechatgptcredential(path, chatgpttokens(current.client_id, grant; post))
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

function oauthcallback(receive, state, path)
    received = Threads.Atomic{Bool}(false)
    function handler(request)
        target = HTTP.URI(request.target)
        query = HTTP.queryparams(target.query)
        authorized = request.method == "GET" && target.path == path && get(query, "state", "") == state
        if authorized && !Threads.atomic_cas!(received, false, true)
            receive(request.target)
            HTTP.Response(200; headers=["Content-Type" => "text/plain; charset=utf-8", "Cache-Control" => "no-store"],
                body="Return to jf to finish signing in.")
        else
            HTTP.Response(403)
        end
    end
    handler
end

function chatgptlogin(path=chatgptauthpath(); notify, post=HTTP.post, port=CHATGPT_CALLBACK_PORT, timeout=300)
    device = chatgptdevice(path)
    verifier, state, nonce = oauthrandom(), oauthrandom(), oauthrandom()
    result = Channel{Dict{String,String}}(1)
    handler = oauthcallback(url -> put!(result, HTTP.queryparams(HTTP.URI(url).query)), state, CHATGPT_CALLBACK_PATH)
    server = HTTP.serve!(handler, "127.0.0.1", port; read_timeout=5, write_timeout=5)
    timer = Timer(_ -> close(result), timeout)
    redirect_uri = chatgptredirect(HTTP.port(server))
    authorization = try
        notify(chatgptauthorize(device, verifier, state, nonce, redirect_uri))
        fetch(result)
    finally
        close(timer)
        close(server)
    end
    lockcredential(path) do
        code, client_id = authorization["code"], strip(authorization["client_id"])
        credential = chatgpttokens(client_id, (grant_type="authorization_code", code, code_verifier=verifier, redirect_uri); post)
        savechatgptcredential(path, credential)
    end
end

function chatgptlogout(path=chatgptauthpath())
    isdir(dirname(path)) && lockcredential(() -> rm(path; force=true), path)
    path
end
