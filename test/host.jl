@testset "Compaction queues between complete turns" begin
    mktempdir() do directory
        started, release, requests = Channel{Bool}(1), Channel{Bool}(1), Channel{Tuple}(2)
        firstreply = (request, emit) -> (put!(started, true); take!(release); FinalResponse("first complete"))
        replies = (first=firstreply, second=(request, emit) -> FinalResponse("second complete"))
        provider = (request, emit) -> (put!(requests, request.history); replies[Symbol(last(request.history).content)](request, emit))
        host = Host(Scenarios.fixture(directory; provider); session=Session(:compaction))
        first = submit(host, "first")
        bind(started, first.task)
        take!(started)
        compacted = submit(host, "/compact retained summary")
        second = submit(host, "second")
        @test !istaskdone(compacted.task)
        @test !istaskdone(second.task)
        put!(release, true)
        completed = fetch(second)
        @test map(event -> event.content, completed.history) == ("first", "first complete", "retained summary", "second", "second complete")
        @test fetch(compacted).history === completed.history[begin:3]
        @test length(take!(requests)) == 1
        @test map(event -> event.content, take!(requests)) == ("retained summary", "second")
        @test activesession(host).history === completed.history
        @test restore(hoststate(host).agent.plugins.journal(:load, :compaction)).history === completed.history
    end
end

@testset "Resume discards a completed stale tail" begin
    mktempdir() do directory
        host = Host(Scenarios.fixture(directory); session=Session(:recovered))
        first = submit(host, "first")
        original = fetch(first)
        hoststate(host).agent.plugins.journal(:append, Commit(:restored, original, (ContextChanged("recovered summary"),)))
        recovered = submit(host, "/resume recovered")
        @test !haskey(hoststate(host).runs, :recovered)
        @test last(recovered.history).content == "recovered summary"
        continued = fetch(submit(host, "continue"))
        @test continued.history[begin:3] === recovered.history
        @test map(event -> event.content, continued.history) == ("first", "Complete", "recovered summary", "continue", "Complete")
    end
end

@testset "Resume retains an unfinished session writer" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        firstreply = (request, emit) -> (put!(started, true); take!(release); FinalResponse("first complete"))
        replies = (first=firstreply, second=(request, emit) -> FinalResponse("second complete"))
        provider = (request, emit) -> replies[Symbol(last(request.history).content)](request, emit)
        host = Host(Scenarios.fixture(directory; provider); session=Session(:active))
        first = submit(host, "first")
        bind(started, first.task)
        take!(started)
        recovered = submit(host, "/resume active")
        @test map(event -> event.content, recovered.history) == ("first",)
        @test hoststate(host).runs.active === first
        second = submit(host, "second")
        @test !istaskdone(second.task)
        put!(release, true)
        completed = fetch(second)
        @test map(event -> event.content, completed.history) == ("first", "first complete", "second", "second complete")
        @test activesession(host).history === completed.history
    end
end

@testset "Cancellation stops the executing run and queued inputs" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        calls = Threads.Atomic{Int}(0)
        provider = (request, emit) -> (Threads.atomic_add!(calls, 1); put!(started, true); take!(release); ToolRequests((ToolCall(:unexecuted, :write, (path="cancelled.txt", content="never executed")),)))
        host = Host(Scenarios.fixture(directory; provider); session=Session(:cancelled))
        first = submit(host, "first")
        bind(started, first.task)
        take!(started)
        second = submit(host, "second")
        submit(host, "/cancel")
        @test all(handle -> !last(handle.control)[], hoststate(host).pending.cancelled)
        put!(release, true)
        completed = fetch(second)
        @test last(fetch(first).history) isa ToolRequests
        @test last(completed.history).content == "second"
        @test calls[] == 1
        @test !isfile(joinpath(directory, "cancelled.txt"))
        compacted = submit(host, ContextChanged("retained after cancellation"))
        fetch(compacted)
        @test hoststate(host).pending.cancelled === (compacted,)
    end
end
