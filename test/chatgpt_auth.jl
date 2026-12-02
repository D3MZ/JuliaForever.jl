using Base64: base64encode
using SHA: sha256

function fixturetokens(; access="jf-fixture-access", refresh="jf-fixture-refresh", expires_in=3600, scope=JF.CHATGPT_SCOPES)
    HTTP.Response(200, JSON.json((; access_token=access, refresh_token=refresh, expires_in, scope, id_token="fixture-id")))
end

@testset "ChatGPT login uses an independent OAuth registration" begin
    mktempdir() do directory
        path = JF.chatgptauthpath(Dict("XDG_STATE_HOME" => directory))
        @test path == joinpath(directory, "jf", "chatgpt.toml")
        pidata = joinpath(directory, "pi")
        mkpath(pidata)
        pifile = joinpath(pidata, "auth.json")
        write(pifile, "unrelated Pi credential")
        forms = Channel{Dict{String,String}}(1)
        tokenserver = HTTP.serve!("127.0.0.1", 0) do request
            put!(forms, HTTP.queryparams(String(request.body)))
            fixturetokens()
        end
        post = (url; options...) -> begin
            @test url == JF.CHATGPT_TOKEN_URL
            @test !options[:retry] && !options[:redirect]
            HTTP.post("http://127.0.0.1:$(HTTP.port(tokenserver))/token"; options...)
        end
        authorization = Ref{Dict{String,String}}()
        notify = url -> begin
            uri = HTTP.URI(url)
            @test uri.scheme == "https" && uri.host == "auth.openai.com"
            @test uri.path == "/api/accounts/authorize"
            query = authorization[] = HTTP.queryparams(uri.query)
            @test query["client_id"] == "dynamic_agent_client"
            @test query["agent_name_hint"] == "Julia Forever"
            @test query["resource"] == "https://api.openai.com/v1"
            @test JF.CHATGPT_DIRECT_SCOPE in split(query["scope"])
            @test query["response_type"] == "code"
            @test query["code_challenge_method"] == "S256"
            @test query["state"] != query["nonce"]
            redirect = query["redirect_uri"]
            @test HTTP.URI(redirect).host == "127.0.0.1"
            @test HTTP.get(redirect * "?error=denied&state=wrong"; status_exception=false).status == 400
            @test HTTP.get(redirect * "?state=$(query["state"])&code=missing_client"; status_exception=false).status == 400
            @test !isready(forms)
            callback = HTTP.escapeuri((state=query["state"], code="example+authorization", client_id="jf-issued-client"))
            @test HTTP.get("$redirect?$callback").status == 200
        end
        try
            withenv("PI_CODING_AGENT_DIR" => pidata) do
                JF.chatgptlogin(path; notify, post, port=0, timeout=5)
                grant = take!(forms)
                @test grant["grant_type"] == "authorization_code"
                @test grant["code"] == "example+authorization"
                @test grant["redirect_uri"] == authorization[]["redirect_uri"]
                @test grant["client_id"] == "jf-issued-client"
                challenge = rstrip(replace(base64encode(sha256(grant["code_verifier"])), '+' => '-', '/' => '_'), '=')
                @test authorization[]["code_challenge"] == challenge
                credential = JF.chatgptcredential(path; post=error)
                @test credential.access == "jf-fixture-access"
                @test credential.client_id == grant["client_id"]
                @test stat(path).mode & 0o077 == 0
                @test !occursin(credential.access, repr(credential))
                JF.chatgptlogout(path)
                @test !isfile(path)
                @test read(pifile, String) == "unrelated Pi credential"
            end
            # Logging out retains this installation's ID, but not the grant.
            @test authorization[]["ext_agent_host_id"] == "urn:uuid:$(JF.chatgptdevice(path))"
            @test_throws JF.ChatGPTAuthError JF.chatgptlogin(path; notify=Returns(nothing), post=error, port=0, timeout=0.05)
            @test !isfile(path)
        finally
            HTTP.forceclose(tokenserver)
        end
    end
end

@testset "ChatGPT refresh serializes rotation and checks the latest saved grant" begin
    mktempdir() do directory
        path = joinpath(directory, "chatgpt.toml")
        JF.savechatgptcredential(path, JF.ChatGPTCredential("expired", "original-refresh", "issued-client", time() - 1))
        count = Threads.Atomic{Int}(0)
        function refresh(url; body, options...)
            Threads.atomic_add!(count, 1)
            @test url == JF.CHATGPT_TOKEN_URL
            @test HTTP.queryparams(body) == Dict("grant_type" => "refresh_token", "refresh_token" => "original-refresh",
                "client_id" => "issued-client", "resource" => JF.CHATGPT_RESOURCE)
            sleep(0.1)
            fixturetokens()
        end
        tasks = [Threads.@spawn JF.chatgptcredential(path; post=refresh) for _ in 1:4]
        @test all(task -> fetch(task).access == "jf-fixture-access", tasks)
        @test count[] == 1
        @test JF.readchatgptcredential(path).refresh == "jf-fixture-refresh"
        @test JF.chatgptcredential(path; rejected="expired", post=error).access == "jf-fixture-access"
        before = read(path, String)
        reject(url; options...) = HTTP.Response(400, "secret diagnostic")
        failure = try
            JF.chatgptcredential(path; rejected="jf-fixture-access", post=reject)
        catch error
            error
        end
        @test failure isa JF.ChatGPTAuthError
        @test occursin("jf login", sprint(showerror, failure))
        @test !occursin("secret diagnostic", sprint(showerror, failure))
        @test read(path, String) == before
    end
end
