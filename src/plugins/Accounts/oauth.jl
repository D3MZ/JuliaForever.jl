function challenge!(login, route, link, code)
    url = only(url for url in (link,) if startswith(url, "https://") && isweburl(url))
    put!(login.pages, LoginPage(; kind=:device, title=account(route).name, url, code, detail="Open the link and enter this code."))
end

function connect!(login, host, route, ::Val{:device})
    config = oauth(route)
    fields = (; config.client_id, get(config, :fields, (;))...)
    device = JSON.parse(exchange(config.device, fields).body)
    challenge!(login, route, get(device, "verification_uri_complete", device["verification_uri"]), device["user_code"])
    grant = (; config.client_id, device_code=device["device_code"], grant_type="urn:ietf:params:oauth:grant-type:device_code")
    interval = get(device, "interval", ACCOUNT_SETTINGS.device_interval_seconds)
    deadline = time() + get(device, "expires_in", ACCOUNT_SETTINGS.timeout_seconds)
    while time() + interval <= deadline && isopen(login)
        sleep(interval)
        if isopen(login)
            # RFC 8628 communicates pending authorization and the next polling interval in HTTP 400 responses.
            data = JSON.parse(exchange(config.token, grant; status_exception=false).body)
            status = get(data, "error", "")
            if status == "slow_down"
                interval = get(data, "interval", interval + ACCOUNT_SETTINGS.device_interval_seconds)
            elseif status != "authorization_pending"
                if haskey(data, "access_token")
                    connected!(login, host, route, tokens(route, data))
                else
                    finished!(login, get(data, "error_description", data["error"]))
                end
                break
            end
        end
    end
end

function connect!(login, host, route::Codex, ::Val{:codex})
    result = withcodex(; timeout=ACCOUNT_SETTINGS.timeout_seconds) do process
        start = codexrpc(process, 2, "account/login/start", (type="chatgptDeviceCode",))
        challenge!(login, route, start.verificationUrl, start.userCode)
        Threads.@spawn begin
            wait(login.closed)
            killprocess(process)
        end
        notifications = (jsoninput(line) for line in eachline(process))
        collect(Iterators.take((item.params for item in notifications if get(item, :method, "") == "account/login/completed" && item.params.loginId == start.loginId), 1))
    end
    for item in result
        item.success ? connect!(login, host, route, Val(:use)) : finished!(login, item.error)
    end
end

callback(::ChatGPT) = (CHATGPT_CALLBACK_PORT, CHATGPT_CALLBACK_PATH)
callback(route) = (oauth(route).port, oauth(route).path)
redirect(::Union{Anthropic,OpenRouter}, port, path) = "http://localhost:$port$path"
redirect(route, port, path) = "http://127.0.0.1:$port$path"

function authorize(route::OpenRouter, fields, verifier, state, nonce, callback_url)
    query = HTTP.escapeuri((; callback_url, state, code_challenge=base64url(sha256(verifier)), code_challenge_method="S256"))
    "$(oauth(route).authorize)?$query"
end

function redeem(route::OpenRouter, grant, fields, nonce, state)
    body = (; grant.code, grant.code_verifier, code_challenge_method="S256")
    response = exchange(oauth(route).token, body; form=false)
    Access(JSON.parse(response.body)["key"], fields)
end

function authorize(::ChatGPT, fields, verifier, state, nonce, redirect_uri)
    chatgptauthorize(chatgptdevice(chatgptauthpath()), verifier, state, nonce, redirect_uri)
end
function authorize(route, fields, verifier, state, nonce, redirect_uri)
    config = oauth(route)
    client_id = route isa Ultra ? fields["client_id"] : config.client_id
    params = route isa Ultra ? (; nonce) : (code="true",)
    query = HTTP.escapeuri((; client_id, response_type="code", redirect_uri, config.scope, state,
        code_challenge=base64url(sha256(verifier)), code_challenge_method="S256", params...))
    "$(config.authorize)?$query"
end

redeem(route::Anthropic, fields, client, nonce, state) = tokens(route, grant(route, (; fields..., state)))
redeem(::ChatGPT, grant, fields, nonce, state) = chatgpttokens(fields["client_id"], grant)

function connect!(login, host, route::Ultra, ::Val{:browser})
    config = oauth(route)
    if haskey(ENV, config.client_id_env)
        browser!(login, host, route, googlekey(ENV[config.client_id_env], ENV[config.client_secret_env]))
    else
        title = account(route).name
        detail = "Use a Google-approved desktop OAuth client for JF."
        ask!(login, LoginPage(; kind=:text, title, label="Client ID", detail)) do client
            ask!(login, LoginPage(; kind=:key, title, label="Client secret", detail)) do secret
                browser!(login, host, route, googlekey(client, secret))
            end
        end
    end
end
connect!(login, host, route, ::Val{:browser}) = browser!(login, host, route, Dict{String,String}())

function browser!(login, host, route, fields)
    verifier, state, nonce = oauthrandom(), oauthrandom(), oauthrandom()
    port, path = callback(route)
    handler = oauthcallback(target -> redirect!(login, target), state, path)
    server = HTTP.serve!(handler, "127.0.0.1", port; read_timeout=5, write_timeout=5)
    redirect_uri = redirect(route, HTTP.port(server), path)
    replies = try
        url = authorize(route, fields, verifier, state, nonce, redirect_uri)
        detail = route isa Ultra ? oauth(route).notice : "Return here after signing in."
        put!(login.pages, LoginPage(; kind=:browser, title=account(route).name, url, label="Redirect URL", detail))
        collect(reply(login, :redirect))
    finally
        close(server)
    end
    for target in replies
        query = HTTP.queryparams(HTTP.URI(target).query)
        if query["state"] == state
            if haskey(query, "error")
                finished!(login, get(query, "error_description", query["error"]))
            else
                route isa ChatGPT && (fields["client_id"] = query["client_id"])
                grant = (; grant_type="authorization_code", code=query["code"], code_verifier=verifier, redirect_uri)
                key = redeem(route, grant, fields, nonce, state)
                key === nothing || connected!(login, host, route, key)
            end
        end
    end
end
