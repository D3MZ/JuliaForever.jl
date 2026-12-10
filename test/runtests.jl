using Test
using JuliaForever5

const JF = JuliaForever5

@testset "Codex media uses the subscription" begin
    mktempdir() do root
        agent = JF.appagent(; root, path=nothing, env=Dict("JULIAFOREVER_CODEX" => "1"))
        @test agent.plugins.dictation isa DraftAction
        @test agent.plugins.image_generation isa JF.CodexImages
        @test haskey(agent.settings.tools, :generate_image)
        @test agent.plugins.live_voice.open isa JF.CodexVoice
        @test JF.interaction(:live_voice, agent.plugins.live_voice).transport == "webrtc"

        env = Dict("JULIAFOREVER_CODEX" => "1", "OPENAI_API_KEY" => "test-platform-key")
        @test JF.appagent(; root, path=nothing, env).plugins.live_voice.open isa JF.CodexVoice
        env["JULIAFOREVER_CODEX"] = "0"
        @test JF.appagent(; root, path=nothing, env).plugins.live_voice.open isa JF.LiveVoice
        @test JF.command("/voice").name === :voice

        offer = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
        refreshes = Bool[]
        credential(; refreshToken) = (push!(refreshes, refreshToken); refreshToken ? "renewed" : "expired")
        function post(url; headers, body, redirect, kwargs...)
            @test url == JF.CODEX_CALL_URL
            @test !redirect
            @test JF.jsoninput(body).sdp == offer
            request = Dict(headers)
            @test request["openai-alpha"] == "quicksilver=v2"
            request["Authorization"] == "Bearer expired" && return JF.HTTP.Response(401)
            JF.HTTP.Response(201, ["Location" => "/v1/live/rtc_fixture"], offer)
        end
        call = JF.codexcall(agent.plugins.live_voice.open, offer; credential, post)
        @test refreshes == [false, true]
        @test call.id == "rtc_fixture" && call.answer == offer
        @test Dict(call.headers)["Authorization"] == "Bearer renewed"
    end
end

function capability(catalogue, role)
    only(entry for entry in catalogue.components if entry.id == string(role))
end

@testset "Discovered plugins and profile snapshots" begin
    mktempdir() do directory
        extensions = mkdir(joinpath(directory, "extensions"))
        write(joinpath(extensions, "echo.jl"), """
            using JuliaForever5
            Plugin(:echo, _ -> request -> request.arguments.text;
                name="Echo", description="Returns the text it receives.",
                tools=(echo=ToolSpec(:echo, "Return text.", (; type="object"),
                    arguments -> Invocation{:echo}(:echo, arguments)),))
            """)
        profile = joinpath(directory, "profile.toml")
        write(profile, """
            [plugins]
            roots = ["extensions"]
            [codex]
            enabled = false
            """)
        agent = configuredagent(profile; root=directory)
        @test haskey(agent.plugins, :echo)
        @test haskey(agent.settings.tools, :echo)

        requests = Channel{Any}(2)
        respond = (request, _) -> begin
            if last(request.history) isa UserMessage
                put!(requests, Tuple(tool.name for tool in request.tools))
                any(tool -> tool.name === :echo, request.tools) || return FinalResponse("Echo unavailable")
                return ToolRequests((ToolCall(:call_echo, :echo, (; text="discovered")),))
            end
            FinalResponse(only(last(request.history).results).value)
        end
        host = Host(AgentSpec(merge(agent.plugins, (; provider=respond, authentication=Returns(Dict{String,String}()), logging=Returns(nothing))), agent.settings))
        controller = ComponentController(host)
        firstcatalogue = componentcatalog(controller)
        @test capability(firstcatalogue, :echo).name == "Echo"
        @test capability(firstcatalogue, :provider).required
        @test_throws ArgumentError setcomponent!(controller, :provider, false)

        ready = Channel{Nothing}(1)
        release = Channel{Nothing}(1)
        gate = captured -> begin
            provider = (request, emit) -> begin
                if last(request.history) isa UserMessage
                    put!(ready, nothing)
                    take!(release)
                end
                respond(request, emit)
            end
            AgentSpec(merge(captured.plugins, (; provider)), captured.settings)
        end
        before = submit(host, :main, UserMessage("Before toggle"); adapt=gate)
        timedwait(() -> isready(ready) || istaskdone(before.task), 10) === :ok && isready(ready) || error("Run did not reach the provider.")
        take!(ready)
        try
            disabled = setcomponent!(controller, :echo, false)
            @test !capability(disabled, :echo).enabled
            @test !haskey(hoststate(host).agent.settings.tools, :echo)
            @test componentcatalog(controller).generation == disabled.generation
        finally
            put!(release, nothing)
        end
        @test last(fetch(before).history).content == "discovered"
        @test :echo in take!(requests)

        after = submit(host, :main, UserMessage("After toggle"))
        @test last(fetch(after).history).content == "Echo unavailable"
        @test :echo ∉ take!(requests)
        @test capability(setcomponent!(controller, :echo, true), :echo).enabled
        @test haskey(hoststate(host).agent.settings.tools, :echo)

        setcomponent!(controller, :echo, false)
        replacement = Returns("replacement")
        updateplugins!(host.registry, (; echo=replacement))
        @test capability(componentcatalog(controller), :echo).enabled
        @test hoststate(host).agent.plugins.echo === replacement
        @test haskey(hoststate(host).agent.settings.tools, :echo)

        updateplugins!(host.registry; remove=(:echo,))
        @test !haskey(hoststate(host).agent.settings.tools, :echo)
        @test all(entry -> entry.id != "echo", componentcatalog(controller).components)

        disabledprofile = joinpath(directory, "disabled.toml")
        write(disabledprofile, """
            [plugins]
            roots = ["extensions"]
            disabled = ["echo", "web", "shell"]
            [codex]
            enabled = false
            """)
        inactive = configuredagent(disabledprofile; root=directory)
        @test all(role -> !haskey(inactive.plugins, role), (:echo, :web, :shell))
        @test all(name -> !haskey(inactive.settings.tools, name), (:echo, :shell))
        @test_throws ArgumentError serveweb(Host(inactive); port=0)

        duplicate = joinpath(extensions, "duplicate.jl")
        write(duplicate, replace(read(joinpath(extensions, "echo.jl"), String), "Plugin(:echo" => "Plugin(:other"))
        @test_throws ArgumentError configuredagent(profile; root=directory)
    end
end

for suite in ("mailbox", "storage_channels", "core_channels", "cli_channels", "web_channels", "terminal_channels", "auth_owner")
    include(suite * ".jl")
end
