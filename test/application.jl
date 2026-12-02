const JF = JuliaForever5

include("chatgpt_auth.jl")

@testset "Application defaults and saved preferences" begin
    mktempdir() do directory
        path = joinpath(directory, "config", "preferences.toml")
        env = Dict{String,String}()
        plugins = merge(baseplugins(; root=directory), (; logging=Returns(nothing)))
        app(; environment=env) = JF.apphost(; path, env=environment, plugins)
        host = app()
        settings = hoststate(host).agent.settings
        @test (settings.model.protocol, settings.model.model, settings.model.thinking) == (:chatgpt, "gpt-6.2-sol", "max")
        @test authheaders(settings.authentication) == ()
        @test occursin("(openai) gpt-6.2-sol • max", submit(host, "/settings"))
        @test occursin("Fast: gpt-6-luna • low", submit(host, "/settings"))
        @test !isfile(path)
        @test occursin("jf login", submit(host, "/login"))
        @test submit(host, "/model") == "Usage: /model ID"
        @test startswith(submit(host, "/thinking unknown"), "Usage:")
        @test !isfile(path)
        @test submit(host, "/model openai/custom") == "Model: openai/custom"
        @test submit(host, "/thinking next") == "Thinking: off"
        @test hoststate(app()).agent.settings.model.thinking == "off"
        @test submit(host, "/thinking low") == "Thinking: low"
        @test submit(host, "/skills first second") == "first, second"
        fresh = app()
        saved = hoststate(fresh).agent.settings
        @test (saved.model.model, saved.model.thinking, saved.skills.selected) == ("openai/custom", "low", ("first", "second"))
        @test stat(path).mode & 0o077 == 0
        @test submit(fresh, "/skills") == "No skills selected"
        @test isempty(hoststate(app()).agent.settings.skills.selected)
        @test submit(host, "/fastmodel smaller") == "Fast model: smaller"
        @test submit(host, "/fastthinking minimal") == "Fast thinking: minimal"
        @test hoststate(app()).agent.settings.fast == (model="smaller", thinking="minimal")
        @test hoststate(app()).agent.settings.model.model == "openai/custom"
        @test submit(host, "/fastmodel off") == "Fast model disabled."
        @test occursin("Set a Fast model", submit(app(), "/compact"))

        api = Dict("JULIAFOREVER_PROTOCOL" => "responses", "JULIAFOREVER_MODEL" => "api-override",
                   "JULIAFOREVER_CREDENTIAL" => "TEMP_API_VARIABLE")
        overridden = app(; environment=api)
        @test hoststate(overridden).agent.settings.authentication.environment == "TEMP_API_VARIABLE"
        @test hoststate(overridden).agent.settings.model.model == "api-override"
        @test isempty(hoststate(overridden).agent.settings.fast.model)
        @test startswith(submit(overridden, "/thinking max"), "Use the provider")
        @test submit(overridden, "/model api-saved") == "Model: api-saved"
        delete!(api, "JULIAFOREVER_MODEL")
        @test hoststate(app(; environment=api)).agent.settings.model.model == "api-saved"
        @test hoststate(app()).agent.settings.model.model == "openai/custom"
        @test !occursin("TEMP_API_VARIABLE", read(path, String))
        @test JF.apppreferences(Dict("XDG_CONFIG_HOME" => directory)) == joinpath(directory, "jf", "preferences.toml")
    end
end

@testset "Browser launcher uses the app profile" begin
    mktempdir() do root
        cd(root) do
            withenv("JF_CONFIG" => joinpath(root, "preferences.toml"), "JULIAFOREVER_MODEL" => "browser-fixture") do
                output = IOBuffer()
                server = JF.appweb(; port=0, output)
                try
                    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
                    @test occursin(endpoint, String(take!(output)))
                    @test occursin("Julia Forever", String(HTTP.get(endpoint; proxy=nothing).body))
                    @test occursin("browser-fixture", String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
                    @test all(path -> HTTP.get(endpoint * path; proxy=nothing).status == 200, ("/app.js", "/style.css"))
                    @test readdir(joinpath(root, ".juliaforever")) == ["web"]
                finally
                    close(server)
                end
            end
        end
    end
end

@testset "ChatGPT response, tool history, and usage" begin
    response = JF.jsoninput("""
        {"role":"assistant","content":[{"type":"text","text":"Checking"},
        {"type":"toolCall","id":"call_1","name":"julia","arguments":{"code":"6*7"}}],
        "usage":{"input":3,"output":5,"cacheRead":7,"cacheWrite":0,"reasoning":2}}
        """)
    turn = JF.pireply(response)
    @test turn isa ToolRequests
    @test only(turn.calls).arguments.code == "6*7"
    @test turn.usage == (input=10, output=5, cached=7, reasoning=2)
    result = ToolsCompleted((ToolResult(:call_1, 42),))
    history = JF.pihistory((UserMessage("Check"), turn, result))
    @test getproperty.(history, :role) == ["user", "assistant", "toolResult"]
    @test history[2] === response
    @test history[3].toolName == "julia"
    @test only(history[3].content).text == "42"
    @test JF.pihistory((result,)) == []
    imported = JF.pihistory((ToolRequests(turn.calls; content="Import me"), result))
    @test imported[1].content[1].text == "Import me"
    @test imported[1].content[2].type == "toolCall"
    @test imported[1].content[2].arguments.code == "6*7"
end

function checksubscriptionbridge(root)
    agent = JF.appagent(; path=nothing, env=Dict{String,String}(), root)
    request = (; model=agent.settings.model, system="fixture", history=(UserMessage("probe"),), tools=(), headers=(), options=(;))
    path = JF.chatgptauthpath()
    mkpath(dirname(path))
    access = "jf-fixture-access"
    JF.savechatgptcredential(path, JF.ChatGPTCredential(access, "original-refresh", "issued-client", time() + 3600))
    deltas = StreamDelta[]
    reply = provider(request, delta -> push!(deltas, delta))
    @test reply isa FinalResponse
    @test reply.content == "fixture reply"
    @test reply.native.context_window == 272_000
    @test JF.terminalreport((reply,)).usd == 0.012
    @test only(deltas).text == "fixture "
    withenv("JF_TEST_EFFORT" => "high") do
        @test provider(request, identity) isa JF.ChatGPTFailure
    end
    for scenario in ("drop-once", "server-error")
        withenv("JF_TEST_STREAM" => scenario) do
            empty!(deltas)
            @test provider(request, delta -> push!(deltas, delta)).content == "fixture reply"
            @test only(deltas).text == "fixture "
        end
    end
    for (scenario, detail) in (("drop-twice", "interrupted again after retrying"), ("partial", "after the reply began"),
                               ("quota", "rate or subscription limit"), ("unavailable", "HTTP 503"))
        withenv("JF_TEST_STREAM" => scenario) do
            empty!(deltas)
            failure = provider(request, delta -> push!(deltas, delta))
            @test failure isa JF.ChatGPTFailure
            @test occursin(detail, failure.message)
            @test !occursin("private fixture details", failure.message)
            @test length(deltas) == (scenario == "partial" ? 1 : 0)
        end
    end
    withenv("JF_TEST_REJECT_ACCESS" => access) do
        function refresh(url; body, options...)
            @test HTTP.queryparams(body)["refresh_token"] == "original-refresh"
            fixturetokens(; access="jf-fixture-access-rotated")
        end
        @test provider(Val(:chatgpt), request, identity; post=refresh) isa FinalResponse
        @test JF.readchatgptcredential(path).access == "jf-fixture-access-rotated"
    end

    JF.chatgptlogout()
    plugins = merge(agent.plugins, (; journal=MemoryJournal()))
    host = Host(AgentSpec(plugins, agent.settings))
    session = fetch(submit(host, "probe"))
    @test occursin("Run `jf login`", plainview(session))
    @test occursin("will not fall back to an API key", plainview(session))
    @test last(session.history) isa JF.ChatGPTFailure
    @test fetch(submit(host, "try again")).history[end-1].content == "try again"
    events = map(JF.jsoninput, readlines(joinpath(root, ".juliaforever", "events.jsonl")))
    @test count(event -> event.event == "provider_failed", events) == 2
end

@testset "Subscription transport via the SDK bridge (offline fixture)" begin
    if JF.pinode() === nothing
        @test_skip false
    else
        fixture = joinpath(@__DIR__, "fixtures", "pi-sdk.mjs")
        mktempdir() do root
            withenv("JF_PI_SDK" => fixture, "XDG_STATE_HOME" => root, "OPENAI_API_KEY" => "sk-not-a-real-key") do
                checksubscriptionbridge(root)
            end
        end
    end
end
