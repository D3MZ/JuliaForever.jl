withenv("JULIAFOREVER_PROTOCOL" => nothing, "JULIAFOREVER_ENDPOINT" => nothing, "JULIAFOREVER_MODEL" => nothing, "JULIAFOREVER_CREDENTIAL" => nothing) do
    @testset "Partial TOML profiles preserve executable defaults" begin
        mktempdir() do directory
            path = joinpath(directory, "profile.toml")
            write(path, """
                [model]
                protocol = "anthropic"
                model = "profile-model"
                endpoint = "http://profile-endpoint"
                [model.options]
                max_tokens = 1024
                temperature = 0.25
                [authentication]
                environment = "PROFILE_CREDENTIAL"
                [limits]
                turns = 3
                [skills]
                selected = ["precise"]
                """)
            plugins = Scenarios.fixture(directory).plugins
            overrides = (model=(model="override-model", options=(max_tokens=2048,)), skills=(roots=(directory,),))
            agent = configuredagent(path; plugins, overrides)
            @test agent.settings.model.protocol === :anthropic
            @test agent.settings.model.model == "override-model"
            @test agent.settings.model.endpoint == "http://profile-endpoint"
            @test agent.settings.model.options[(:max_tokens, :temperature)] == (max_tokens=2048, temperature=0.25)
            @test agent.settings.authentication.protocol === :anthropic
            @test agent.settings.authentication.environment == "PROFILE_CREDENTIAL"
            @test agent.settings.limits == (turns=3, tokens=Inf)
            @test agent.settings.skills == (roots=(directory,), selected=("precise",))
            @test last(fetch(spawnrun(agent, Session(:configured), UserMessage("Run with partial settings"))).history).content == "Complete"
        end
    end

    @testset "Final model protocol supplies endpoint and credential defaults" begin
        mktempdir() do directory
            path = joinpath(directory, "profile.toml")
            write(path, "[model]\nprotocol = \"anthropic\"\nmodel = \"profile-model\"\n")
            plugins = Scenarios.fixture(directory).plugins
            anthropic = configuredagent(path; plugins).settings
            @test requesturl(anthropic.model) == "https://api.anthropic.com/v1/messages"
            @test anthropic.authentication.protocol === :anthropic
            @test anthropic.authentication.environment == "ANTHROPIC_API_KEY"
            gemini = configuredagent(path; plugins, overrides=(model=(protocol=:gemini,),)).settings
            @test requesturl(gemini.model) == "https://generativelanguage.googleapis.com/v1beta/models/profile-model:streamGenerateContent?alt=sse"
            @test gemini.authentication.protocol === :gemini
            @test gemini.authentication.environment == "GEMINI_API_KEY"
            unauthenticated = configuredagent(path; plugins, overrides=(authentication=(protocol=:none,),)).settings
            @test authheaders(unauthenticated.authentication) == ()
            @test unauthenticated.model.protocol === :anthropic
        end
    end

    @testset "Explicit environment and profile settings remain authoritative" begin
        mktempdir() do directory
            path = joinpath(directory, "profile.toml")
            write(path, "[model]\nprotocol = \"anthropic\"\nmodel = \"profile-model\"\n")
            plugins = Scenarios.fixture(directory).plugins
            withenv("JULIAFOREVER_PROTOCOL" => "responses", "JULIAFOREVER_ENDPOINT" => "http://environment-endpoint", "JULIAFOREVER_CREDENTIAL" => "ENVIRONMENT_CREDENTIAL") do
                settings = configuredagent(path; plugins).settings
                @test settings.model.protocol === :anthropic
                @test settings.model.endpoint == "http://environment-endpoint"
                @test settings.authentication.protocol === :anthropic
                @test settings.authentication.environment == "ENVIRONMENT_CREDENTIAL"
                overrides = (model=(endpoint="http://override-endpoint",), authentication=(environment="OVERRIDE_CREDENTIAL",))
                changed = configuredagent(path; plugins, overrides).settings
                @test changed.model.endpoint == "http://override-endpoint"
                @test changed.authentication.environment == "OVERRIDE_CREDENTIAL"
                @test defaultsettings().model.protocol === :responses
                @test defaultsettings().authentication.protocol === :responses
            end
        end
    end
end
