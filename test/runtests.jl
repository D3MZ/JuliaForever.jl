using Test
using JuliaForever5

const JF = JuliaForever5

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
