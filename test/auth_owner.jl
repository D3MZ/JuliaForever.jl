@testset "Credential reads do not start an owner" begin
    mktempdir() do directory
        path = joinpath(directory, "auth.toml")
        previous = JF.request(length, JF.AUTHOWNERS())
        @test_throws JF.ChatGPTAuthError JF.chatgptcredential(path)
        @test isempty(readdir(directory))
        JF.savechatgptcredential(path, JF.ChatGPTCredential("current", "refresh", "client", time() + 3600))
        @test JF.chatgptcredential(path).access == "current"
        @test readdir(directory) == ["auth.toml"]
        @test JF.request(length, JF.AUTHOWNERS()) == previous
    end
end

function authclients(path; operation="credential", rejected="")
    script = """
        using JuliaForever5
        const JF = JuliaForever5
        println("ready"); flush(stdout); readline(stdin)
        value = ARGS[2] == "device" ? string(JF.chatgptdevice(ARGS[1])) : JF.chatgptcredential(ARGS[1]; rejected=isempty(ARGS[3]) ? nothing : ARGS[3]).access
        println(value); flush(stdout); readline(stdin)
        """
    command = `$(Base.julia_cmd()) --startup-file=no --project=$(dirname(@__DIR__)) --threads=2 -e $script $path $operation $rejected`
    processes = [open(command, "r+") for _ in 1:2]
    try
        @test all(process -> readline(process) == "ready", processes)
        foreach(process -> (println(process, "go"); flush(process)), processes)
        values = readline.(processes)
        foreach(process -> (println(process, "done"); flush(process)), processes)
        foreach(wait, processes)
        @test all(success, processes)
        values
    finally
        foreach(close, processes)
    end
end

@testset "Independent processes elect one credential owner" begin
    mktempdir() do directory
        path = joinpath(directory, "auth.toml")
        devices = authclients(path; operation="device")
        @test first(devices) == last(devices)
        @test JF.UUID(first(devices)) isa JF.UUID
        @test length(read(path * ".owner")) == 32
        @test stat(path * ".owner").mode & 0o777 == 0o600
        @test JF.authaddress(joinpath(directory, "..", basename(directory), "auth.toml")).secret == read(path * ".owner")
    end
end

@testset "One refresh for concurrent independent clients" begin
    mktempdir() do directory
        path = joinpath(directory, "auth.toml")
        JF.savechatgptcredential(path, JF.ChatGPTCredential("expired", "refresh-0", "client", time() - 1))
        attempts = JF.Mailbox(Ref(0))
        provider = JF.HTTP.serve!("127.0.0.1", 0) do message
            count = JF.request(value -> (value[] += 1), attempts)
            fields = JF.HTTP.queryparams(String(message.body))
            response = (; access_token="access-$count", refresh_token="refresh-$count", expires_in=3600, scope=JF.CHATGPT_DIRECT_SCOPE)
            JF.HTTP.Response(get(fields, "refresh_token", "") == "refresh-$(count - 1)" ? 200 : 400, JF.JSON.json(response))
        end
        post = (_,; options...) -> JF.HTTP.post("http://127.0.0.1:$(JF.HTTP.port(provider))/token"; options...)
        address = JF.authaddress(path)
        owner = JF.authstart(address; post)
        try
            @test authclients(path) == ["access-1", "access-1"]
            @test JF.request(getindex, attempts) == 1
            @test authclients(path; rejected="access-1") == ["access-2", "access-2"]
            @test JF.request(getindex, attempts) == 2
            @test JF.readchatgptcredential(path).refresh == "refresh-2"

            wrong = copy(address.secret)
            wrong[3] ⊻= 0xff
            @test_throws JF.ChatGPTAuthError JF.authconnect(Returns(nothing), merge(address, (; secret=wrong)))
            @test JF.request(getindex, attempts) == 2
            @test JF.chatgptcredential(path).access == "access-2"

            socket = JF.HTTP.WebSockets.open("ws://127.0.0.1:$(address.port)/"; proxy=nothing, redirect=false)
            JF.HTTP.WebSockets.send(socket, zeros(UInt8, 32))
            JF.HTTP.WebSockets.receive(socket)
            JF.HTTP.WebSockets.send(socket, zeros(UInt8, 32))
            JF.authwrite(socket, (; operation="logout"))
            @test_throws JF.HTTP.WebSockets.WebSocketError JF.HTTP.WebSockets.receive(socket)
            close(socket)
            @test isfile(path)

            JF.chatgptlogout(path)
            @test !isfile(path)
            exchange = (_,; options...) -> JF.HTTP.Response(200, JF.JSON.json((; access_token="signed-in", refresh_token="new-refresh", expires_in=3600, scope=JF.CHATGPT_DIRECT_SCOPE, id_token="id")))
            JF.authrequest(path, (; operation="exchange", client_id="client", grant=(; grant_type="authorization_code", code="code")); post=exchange)
            @test JF.chatgptcredential(path).access == "signed-in"
        finally
            close(owner)
            JF.HTTP.forceclose(provider)
            close(attempts)
        end
    end
end

@testset "Owner death does not replay accepted refresh" begin
    mktempdir() do directory
        path = joinpath(directory, "auth.toml")
        JF.savechatgptcredential(path, JF.ChatGPTCredential("expired", "refresh", "client", time() - 1))
        script = """
            using JuliaForever5
            const JF = JuliaForever5
            path = ARGS[1]
            post = (_,; options...) -> begin
                write(path * ".attempts", "1")
                sleep(60)
                error("unreachable")
            end
            JF.authstart(JF.authaddress(path); post)
            println("ready"); flush(stdout); readline(stdin)
            """
        process = open(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(@__DIR__)) --threads=2 -e $script $path`, "r+")
        try
            @test readline(process) == "ready"
            attempt = Threads.@spawn try JF.chatgptcredential(path) catch error; error end
            @test timedwait(() -> isfile(path * ".attempts"), 20) === :ok
            kill(process, Base.SIGKILL)
            wait(process)
            @test timedwait(() -> istaskdone(attempt), 10) === :ok
            @test fetch(attempt) isa JF.ChatGPTAuthError
            @test occursin("not retried", fetch(attempt).message)
            @test read(path * ".attempts", String) == "1"
            @test JF.readchatgptcredential(path).access == "expired"

            started, release = Channel{Nothing}(1), Channel{Nothing}(1)
            post = (_,; options...) -> begin
                put!(started, nothing)
                take!(release)
                JF.HTTP.Response(200, JF.JSON.json((; access_token="recovered", refresh_token="rotated", expires_in=3600, scope=JF.CHATGPT_DIRECT_SCOPE)))
            end
            owner = JF.authstart(JF.authaddress(path); post)
            try
                recovery = Threads.@spawn JF.chatgptcredential(path)
                @test timedwait(() -> isready(started), 10) === :ok
                retiring = Threads.@spawn close(owner)
                @test timedwait(() -> !isopen(owner.state), 10) === :ok
                incoming = Threads.@spawn authclients(path)
                @test timedwait(() -> length(JF.HTTP.WebSockets._active_sessions(owner.server)) >= 3 || istaskdone(incoming), 20) === :ok
                @test !istaskdone(incoming)
                restarting = Threads.@spawn JF.authstart(JF.authaddress(path))
                put!(release, nothing)
                @test fetch(recovery).access == "recovered"
                @test fetch(retiring) === nothing
                @test fetch(incoming) == ["recovered", "recovered"]
                replacement = fetch(restarting)
                @test replacement === nothing || replacement !== owner && isopen(replacement.state)
                @test istaskdone(owner.retired)
            finally
                isready(release) || put!(release, nothing)
                close(owner)
                close(JF.request(owners -> owners[abspath(path)], JF.AUTHOWNERS()))
            end
        finally
            process_running(process) && kill(process, Base.SIGKILL)
            close(process)
        end
    end
end
