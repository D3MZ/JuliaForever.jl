import Tachikoma

@testset "Pi-style terminal footer" begin
    jf = JuliaForever5
    agent = jf.appagent(; path=nothing, env=Dict{String,String}())
    host = Host(agent)
    @test submit(host, "/thinking xhigh") == "Thinking: xhigh"
    function reply(input, output, cached, usd)
        usage = (input=input - cached, output=output, cacheRead=cached, cacheWrite=0, cost=(total=usd,))
        jf.pireply((model="gpt-6.2-sol", content=((type="text", text="Reply"),), usage=usage); context_window=272_000)
    end
    older = reply(238_400, 1_380, 208_916, 0.09)
    latest = reply(29_600, 320, 27_084, 0.014)
    initial = Session(:usage, (older,))
    commit = Commit(:run, initial, (UserMessage("Continue"), latest))
    session = restore(commit)
    model = TerminalModel(Base.Fix1(submit, host), initial)
    screen(width=120) = terminalbuffer(model; width, height=20)
    shown(s, width=120) = Tachikoma.find_text(screen(width), s) !== nothing

    # Session totals and latest-request fractions are separate. A live run gives
    # the same footer as opening an already recorded session.
    expected = "↑32k ↓1.7k R236k CH91.5% \$0.104 (sub) 11.0%/272k | (openai) gpt-6.2-sol • xhigh"
    put!(model.inbox, Notice(:usage, :run, :commit, commit))
    Tachikoma.pre_render!(model)
    @test shown(expected)
    for (kind, value) in ((:usage, usage((; session.history, prices=nothing))), (:finished, session))
        put!(model.inbox, Notice(:usage, :run, kind, value))
    end
    Tachikoma.pre_render!(model)
    @test shown(expected)
    @test shown("↑32k ↓1.7k", 24)
    @test !shown("(auto)")

    put!(model.inbox, Notice(:usage, :run, :finished, compact(session, "Summary")))
    Tachikoma.pre_render!(model)
    @test shown("↑32k ↓1.7k R236k CH91.5% \$0.104 (sub) ?/272k")
    @test !shown("11.0%")
    @test submit(host, "/model other-model") == "Model: other-model"
    @test shown("| (openai) other-model • xhigh")
    @test !shown("272k")
end

@testset "Cache writes and supplied API prices" begin
    jf = JuliaForever5
    reply = responseevent(Val(:anthropic), (content=((type="text", text="Reply"),),
        usage=(input_tokens=100, output_tokens=32, cache_read_input_tokens=200, cache_creation_input_tokens=300)))
    session = Session(:api, (reply,))
    settings = (model=Model(protocol=:anthropic, model="example"), prices=(input=2, cached=1, output=1))
    expected = "↑100 ↓32 R200 W300 CH33.3% \$0.001 | (anthropic) example"
    @test jf.terminalfooter(terminalview(session), settings) == expected
    metered = jf.present(terminalview(session), Val(:usage), usage((; session.history, settings.prices)))
    @test jf.terminalfooter(metered, settings) == expected
    @test jf.terminalfooter(terminalview(session), merge(settings, (; prices=nothing))) == "↑100 ↓32 R200 W300 CH33.3% | (anthropic) example"
end
