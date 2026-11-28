using JuliaForever5
using Components
using Test
using Serialization

include("scenarios.jl")

@testset "Plugin composition" begin
    results = Scenarios.evidence()
    for check in results.checks
        @testset "$(check.name)" begin
            @test check.passed
        end
    end
end

@testset "Validation precedes lifecycle effects" begin
    starts = Ref(0)
    runtime = Runtime()
    missing = Component(:missing; requires=(Provider,)) do provider
        starts[] += 1
        provider, Returns(nothing)
    end
    @test_throws KeyError register!(runtime, missing)
    @test starts[] == 0
    @test snapshot(runtime).registered === ()

    duplicates = Tuple(Component(name; provides=(Provider,)) do
        starts[] += 1
        Provider(Returns(FinalResponse("unused"))), Returns(nothing)
    end for name in (:first, :second))
    @test_throws ArgumentError register!(runtime, duplicates...)
    @test starts[] == 0
    @test snapshot(runtime).registered === ()
    @test_throws ArgumentError ToolRequests((ToolCall(:same, :add, (1, 2)), ToolCall(:same, :add, (3, 4))))
    close(runtime)
end

@testset "Journal failure stops effects" begin
    runtime = Runtime()
    providers, observers = Ref(0), Ref(0)
    register!(runtime, components(; provider=history -> (providers[] += 1; FinalResponse("unused")), tools=Returns(nothing), journal=commit -> error("journal unavailable"), observer=commit -> (observers[] += 1))...)
    @test_throws ErrorException collect(Run(runtime[AgentSpec], Session(:failed), UserMessage("persist first")))
    @test providers[] == 0
    @test observers[] == 0
    close(runtime)
end

@testset "Observer failure preserves its committed input" begin
    runtime = Runtime()
    journal = Commit[]
    providers, observers = Ref(0), Ref(0)
    register!(runtime, components(; provider=history -> (providers[] += 1; FinalResponse("resumed")), tools=Returns(nothing), journal=commit -> push!(journal, commit), observer=commit -> (observers[] += 1; error("observer unavailable")))...)
    @test_throws ErrorException collect(Run(runtime[AgentSpec], Session(:observerfailure), UserMessage("already persisted")))
    @test length(journal) == 1
    @test providers[] == 0
    @test observers[] == 1
    restored = restore(only(journal))
    @test only(restored.history).content == "already persisted"
    replace!(runtime, Scenarios.servicecomponent(:observer, Observer, Returns(nothing)))
    resumed = last(collect(Run(runtime[AgentSpec], restored)))
    @test last(resumed.history).content == "resumed"
    @test length(journal) == 2
    @test providers[] == 1
    @test observers[] == 1
    close(runtime)
end

@testset "Interpreters must produce events and make progress" begin
    for events in ((), (42,))
        commits = Ref(0)
        agent = AgentSpec(nextactions, Returns(events), commit -> (commits[] += 1))
        persisted = Session(:invalidresult, (UserMessage("already persisted"),))
        @test_throws MethodError collect(Run(agent, persisted))
        @test commits[] == 0
    end
end

@testset "Contribution registration owns cleanup" begin
    runtime = Runtime()
    lifecycle = Symbol[]
    register!(runtime, components(; provider=Returns(FinalResponse("unused")), tools=Returns(nothing), journal=Returns(nothing))...)
    agent, journal = runtime[AgentSpec], runtime[Journal]
    listener = Component(:listener; requires=(Journal,)) do journal
        push!(lifecycle, :start)
        journal, () -> push!(lifecycle, :stop)
    end
    register!(runtime, listener)
    @test lifecycle == [:start]
    unregister!(runtime, :listener)
    @test lifecycle == [:start, :stop]
    @test runtime[AgentSpec] === agent
    @test runtime[Journal] === journal
    close(runtime)
    @test lifecycle == [:start, :stop]
end

@testset "Iteration inspection and resume" begin
    runtime = Runtime()
    journal = Commit[]
    requests = Ref(0)
    register!(runtime, components(; provider=history -> (requests[] += 1; FinalResponse("complete")), tools=Returns(nothing), journal=commit -> push!(journal, commit))...)
    agent = runtime[AgentSpec]
    run = Run(agent, Session(:inspected), UserMessage("one inference"))
    @test !isempty(run)
    @test isempty(journal)
    submitted = only(collect(Iterators.take(run, 1)))
    @test length(journal) == 1
    @test requests[] == 0
    @test !Base.isdone(run, submitted)
    resumed = collect(Run(agent, submitted))
    @test length(resumed) == 2
    @test length(journal) == 2
    @test requests[] == 1
    @test Base.isdone(run, last(resumed))
    @test collect(Run(agent, last(resumed))) == [last(resumed)]
    @test length(journal) == 2
    @test collect(Run(agent, Session(:empty))) == [Session(:empty)]

    io = IOBuffer()
    serialize(io, last(journal))
    seekstart(io)
    restored = restore(deserialize(io))
    @test restored.id === :inspected
    @test map(event -> event.content, restored.history) == ("one inference", "complete")
    @test requests[] == 1
    @test length(journal) == 2
    @test_throws ArgumentError fork(restored, restored.id)
    close(runtime)
end
