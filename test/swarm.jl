@testset "A started notice publishes the handle before execution" begin
    mktempdir() do directory
        notices = Channel{Notice}(Inf)
        snapshots = Channel{Session}(Inf)
        agent = Scenarios.fixture(directory)
        host = Host(agent)
        initial = Session(:lifecycle, (UserMessage("Retained prefix"), FinalResponse("Retained answer")))
        observe = notice -> (JuliaForever5.observehost(host, notice); put!(notices, notice); put!(snapshots, hoststate(host).sessions.lifecycle))
        handle = spawnrun(agent, initial, UserMessage("Inspect registration"); id=:lifecycle_run, observe)
        started = take!(notices)
        registered = take!(snapshots)
        completed = fetch(handle)
        @test started.kind === :started
        @test started.value === handle
        @test (handle.session, handle.id) == (:lifecycle, :lifecycle_run)
        @test first(handle.events) === started
        @test handle.initial === initial
        @test registered.history === initial.history
        @test completed.history[begin:2] === initial.history
    end
end

@testset "One waiting provider does not block another agent" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        slow = Scenarios.fixture(directory; provider=(request, emit) -> (put!(started, true); take!(release); FinalResponse("slow finished")))
        fast = Scenarios.fixture(directory; provider=(request, emit) -> FinalResponse("fast finished"))
        slowrun = spawnrun(slow, Session(:slow), UserMessage("Wait"))
        bind(started, slowrun.task)
        take!(started)
        fastrun = spawnrun(fast, Session(:fast), UserMessage("Continue"))
        @test last(fetch(fastrun).history).content == "fast finished"
        @test !istaskdone(slowrun.task)
        put!(release, true)
        @test last(fetch(slowrun).history).content == "slow finished"
    end
end

@testset "Tool batch starts all tasks and preserves call order" begin
    mktempdir() do directory
        started, release = Channel{Symbol}(2), Channel{Bool}(2)
        gate = request -> (put!(started, request.arguments.name); take!(release); string(request.arguments.name))
        gatedtool = ToolSpec(:gate, "Wait for the test gate.", (;), arguments -> Invocation{:gate}(:wait, arguments))
        provider = (request, emit) -> ToolRequests((ToolCall(:first, :gate, (name=:first,)), ToolCall(:second, :gate, (name=:second,))))
        agent = Scenarios.fixture(directory; provider, plugins=(; gate), settings=(tools=merge(basetools(), (; gate=gatedtool)),))
        handle = spawnrun(agent, Session(:batch), UserMessage("Start both tools"))
        bind(started, handle.task)
        @test Set((take!(started), take!(started))) == Set((:first, :second))
        stop!(handle)
        put!(release, true)
        put!(release, true)
        completed = fetch(handle)
        results = last(completed.history).results
        @test map(result -> result.id, results) == (:first, :second)
        @test map(result -> result.value, results) == ("first", "second")
    end
end

@testset "Spawning returns before child completion and cancellation propagates" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        childprovider = (request, emit) -> (put!(started, true); take!(release); ToolRequests((ToolCall(:unexecuted, :write, (path="cancelled.txt", content="never executed")),)))
        responses = (parent=(request, emit) -> ToolRequests((ToolCall(:spawned, :spawn, (name="child", prompt="child", through=1)),)), child=childprovider)
        reply(event::UserMessage, request, emit) = responses[Symbol(event.content)](request, emit)
        reply(::ToolsCompleted, request, emit) = FinalResponse("parent complete")
        provider = (request, emit) -> reply(last(request.history), request, emit)
        agent = Scenarios.fixture(directory; provider)
        parent = spawnrun(agent, Session(:parent), UserMessage("parent"))
        toolcommit = first(Iterators.filter(notice -> notice.kind === :commit && last(notice.value.events) isa ToolsCompleted, parent.events))
        child = lock(children -> children[:child], parent.children)
        bind(started, child.task)
        take!(started)
        parentsession = fetch(parent)
        @test only(last(toolcommit.value.events).results).value.run == "child"
        @test !istaskdone(child.task)
        @test length(parentsession.history) == 4
        stop!(parent)
        put!(release, true)
        childsession = fetch(child)
        @test last(childsession.history) isa ToolRequests
        @test !isfile(joinpath(directory, "cancelled.txt"))
        @test child.control[1] === parent.control[1]
        @test parentsession.history[begin:1] === childsession.history[begin:1]
        @test length(parentsession.history) == 4
    end
end

@testset "Same-session host submissions queue inside worker tasks" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        firstreply = (request, emit) -> (put!(started, true); take!(release); FinalResponse("first complete"))
        replies = (first=firstreply, second=(request, emit) -> FinalResponse("second complete"))
        requests = Channel{Tuple}(2)
        provider = (request, emit) -> (put!(requests, request.history); replies[Symbol(last(request.history).content)](request, emit))
        host = Host(Scenarios.fixture(directory; provider); session=Session(:queued))
        firsthandle = submit(host, "first")
        bind(started, firsthandle.task)
        take!(started)
        secondhandle = submit(host, "second")
        @test !istaskdone(firsthandle.task)
        @test !istaskdone(secondhandle.task)
        put!(release, true)
        completed = fetch(secondhandle)
        @test map(event -> event.content, completed.history) == ("first", "first complete", "second", "second complete")
        @test length(take!(requests)) == 1
        @test length(take!(requests)) == 3
        @test activesession(host).history === completed.history
    end
end
