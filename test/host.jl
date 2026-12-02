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

@testset "Resume replaces a completed stale tail" begin
    mktempdir() do directory
        host = Host(Scenarios.fixture(directory); session=Session(:recovered))
        first = submit(host, "first")
        original = fetch(first)
        hoststate(host).agent.plugins.journal(:append, Commit(:restored, original, (ContextChanged("recovered summary"),)))
        restoration = submit(host, "/resume recovered")
        @test hoststate(host).runs.recovered === restoration
        recovered = fetch(restoration)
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
        restoration = submit(host, "/resume active")
        @test !istaskdone(restoration.task)
        @test hoststate(host).runs.active === restoration
        second = submit(host, "second")
        @test !istaskdone(second.task)
        put!(release, true)
        completed = fetch(second)
        @test map(event -> event.content, fetch(restoration).history) == ("first", "first complete")
        @test map(event -> event.content, completed.history) == ("first", "first complete", "second", "second complete")
        @test activesession(host).history === completed.history
    end
end

@testset "Journal restoration leaves the host and other sessions available" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        storage = Journal(joinpath(directory, "journal"))
        saved = Session(:saved, (UserMessage("Pending tool"), ToolRequests((ToolCall(:pending, :write, (path="replayed.txt", content="unused")),))))
        storage(:append, Commit(:saved, Session(:saved), saved.history))
        journaloperation(::Val{:load}, id) = (put!(started, true); take!(release); storage(:load, id))
        journaloperation(::Val{Operation}, value) where Operation = storage(Operation, value)
        journal = (operation, value) -> journaloperation(Val(operation), value)
        modelcalls = Threads.Atomic{Int}(0)
        provider = (request, emit) -> (Threads.atomic_add!(modelcalls, 1); FinalResponse("other session complete"))
        host = Host(Scenarios.fixture(directory; journal, provider); session=Session(:main))
        restoration = submit(host, "/resume saved")
        bind(started, restoration.task)
        take!(started)
        @test restoration.session === :saved
        @test !istaskdone(restoration.task)
        @test hoststate(host).active === :saved
        submit(host, "/new other")
        other = fetch(submit(host, "Continue while the journal waits"))
        @test last(other.history).content == "other session complete"
        @test !istaskdone(restoration.task)
        put!(release, true)
        recovered = fetch(restoration)
        @test map(Scenarios.describe, recovered.history) == map(Scenarios.describe, saved.history)
        @test hoststate(host).sessions.saved.history === recovered.history
        @test hoststate(host).active === :other
        @test !isfile(joinpath(directory, "replayed.txt"))
        @test modelcalls[] == 1
        @test Tuple(notice.kind for notice in restoration.events) == (:started, :finished)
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

@testset "Host snapshots stay stable as sessions accumulate" begin
    mktempdir() do directory
        host = Host(Scenarios.fixture(directory))
        original = hoststate(host)
        for i in 1:32
            submit(host, "/new child-$i")
        end
        current = hoststate(host)
        @test typeof(current) === typeof(original)
        @test collect(keys(original.sessions)) == [:main]
        @test length(keys(current.sessions)) == 33
        @test current.sessions[Symbol("child-32")] === activesession(host)
    end
end

@testset "Child sessions use the same host tail and input queue" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        childreply = (request, emit) -> (put!(started, true); take!(release); FinalResponse("child complete"))
        responses = (parent=(request, emit) -> ToolRequests((ToolCall(:spawned, :spawn, (name="worker", prompt="child")),)), child=childreply, followup=(request, emit) -> FinalResponse("followup complete"))
        reply(event::UserMessage, request, emit) = responses[Symbol(event.content)](request, emit)
        reply(::ToolsCompleted, request, emit) = FinalResponse("parent complete")
        host = Host(Scenarios.fixture(directory; provider=(request, emit) -> reply(last(request.history), request, emit)); session=Session(:parent))
        parent = submit(host, "parent")
        parentsession = fetch(parent)
        child = lock(children -> children[:worker], parent.children)
        bind(started, child.task)
        take!(started)
        @test hoststate(host).runs.worker === child
        @test hoststate(host).pending.worker === (child,)
        @test occursin("worker", submit(host, "/agents"))
        submit(host, "/switch worker")
        followup = submit(host, "followup")
        @test !istaskdone(followup.task)
        @test followup.session === :worker
        put!(release, true)
        completed = fetch(followup)
        @test map(event -> event.content, completed.history) == ("child", "child complete", "followup", "followup complete")
        @test activesession(host).history === completed.history
        @test restore(hoststate(host).agent.plugins.journal(:load, :worker)).history === completed.history
        @test hoststate(host).sessions.parent.history === parentsession.history
    end
end

@testset "A child is independently cancelable through the host" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        childreply = (request, emit) -> (put!(started, true); take!(release); ToolRequests((ToolCall(:unused, :write, (path="cancelled-child.txt", content="unused")),)))
        responses = (parent=(request, emit) -> ToolRequests((ToolCall(:spawned, :spawn, (name="worker", prompt="child")),)), child=childreply)
        reply(event::UserMessage, request, emit) = responses[Symbol(event.content)](request, emit)
        reply(::ToolsCompleted, request, emit) = FinalResponse("parent complete")
        host = Host(Scenarios.fixture(directory; provider=(request, emit) -> reply(last(request.history), request, emit)); session=Session(:parent))
        parent = submit(host, "parent")
        fetch(parent)
        child = lock(children -> children[:worker], parent.children)
        bind(started, child.task)
        take!(started)
        submit(host, "/switch worker")
        submit(host, "/cancel")
        @test !last(child.control)[]
        @test last(parent.control)[]
        put!(release, true)
        completed = fetch(child)
        @test last(completed.history) isa ToolRequests
        @test !isfile(joinpath(directory, "cancelled-child.txt"))
        @test activesession(host).history === completed.history
    end
end

@testset "A later parent turn can explicitly retrieve its earlier child" begin
    mktempdir() do directory
        started, release = Channel{Bool}(1), Channel{Bool}(1)
        childreply = (request, emit) -> (put!(started, true); take!(release); FinalResponse("child result"))
        responses = (parent=(request, emit) -> ToolRequests((ToolCall(:spawned, :spawn, (name="worker", prompt="child")),)), child=childreply, retrieve=(request, emit) -> ToolRequests((ToolCall(:retrieved, :agentresult, (name="worker",)), ToolCall(:listed, :agents, (;)))))
        reply(event::UserMessage, request, emit) = responses[Symbol(event.content)](request, emit)
        reply(event::ToolsCompleted, request, emit) = reply(Val(first(event.results).id), event)
        reply(::Val{:spawned}, event) = FinalResponse("parent complete")
        reply(::Val{:retrieved}, event) = FinalResponse(first(event.results).value.response)
        host = Host(Scenarios.fixture(directory; provider=(request, emit) -> reply(last(request.history), request, emit)); session=Session(:parent))
        parent = submit(host, "parent")
        original = fetch(parent)
        child = lock(children -> children[:worker], parent.children)
        bind(started, child.task)
        take!(started)
        continued = submit(host, "retrieve")
        @test continued.children === parent.children
        @test !istaskdone(continued.task)
        put!(release, true)
        completed = fetch(continued)
        @test last(completed.history).content == "child result"
        @test length(completed.history) == 8
        @test completed.history[begin:4] === original.history
        @test only(last(completed.history[end - 1].results).value).run == "worker"
    end
end

@testset "A stopped child remains retrievable after its tool completes" begin
    mktempdir() do directory
        entered, release = Channel{Bool}(1), Channel{Bool}(1)
        gate = ToolSpec(:gate, "Wait for release", (type="object", properties=(;), required=()), arguments -> Invocation{:gate}(:wait, arguments))
        callback = request -> (put!(entered, true); take!(release); "tool complete")
        responses = (parent=ToolRequests((ToolCall(:spawned, :spawn, (name="worker", prompt="child")),)), child=ToolRequests((ToolCall(:gated, :gate, (;)),)), retrieve=ToolRequests((ToolCall(:retrieved, :agentresult, (name="worker",)),)))
        reply(event::UserMessage) = responses[Symbol(event.content)]
        reply(::ToolsCompleted) = FinalResponse("parent complete")
        agent = Scenarios.fixture(directory; provider=(request, emit) -> reply(last(request.history)), plugins=(gate=callback,), settings=(tools=merge(basetools(), (; gate)),))
        host = Host(agent; session=Session(:parent))
        parent = submit(host, "parent")
        fetch(parent)
        child = lock(children -> children[:worker], parent.children)
        bind(entered, child.task)
        take!(entered)
        stop!(child)
        put!(release, true)
        stopped = fetch(child)
        @test last(stopped.history) isa ToolsCompleted
        @test !istaskfailed(child.task)
        continued = submit(host, "retrieve")
        completed = fetch(continued)
        outcome = only(completed.history[end - 1].results).value
        @test outcome == (; session="worker", response=nothing, status=:stopped, history=stopped.history)
        @test outcome.history === stopped.history
        @test only(last(outcome.history).results).value == "tool complete"
        @test last(completed.history).content == "parent complete"
        @test !istaskfailed(continued.task)
    end
end

@testset "Run results identify stopped histories without a final response" begin
    histories = ((), (UserMessage("input"),), (ToolRequests((); content="pending tool request"),), (ContextChanged("summary"),))
    for history in histories
        session = Session(:stopped, history)
        @test JuliaForever5.runresult(session) == (; session="stopped", response=nothing, status=:stopped, history)
    end
    @test JuliaForever5.runresult(Session(:complete, (FinalResponse("answer"),))) == (; session="complete", response="answer")
end

@testset "Installing a registry snapshot pins each submitted run" begin
    mktempdir() do directory
        started, release = Channel{Bool}(2), Channel{Bool}(2)
        original = (request, emit) -> (put!(started, true); take!(release); FinalResponse("original provider"))
        agent = Scenarios.fixture(directory; provider=original)
        host = Host(agent; session=Session(:profiles))
        first = submit(host, "first")
        take!(started)
        queued = submit(host, "queued before replacement")
        provider = (request, emit) -> FinalResponse("replacement provider")
        updated = AgentSpec(merge(agent.plugins, (; provider)), agent.settings)
        @test JuliaForever5.install!(host, updated) === updated
        installed = submit(host, "submitted after replacement")
        put!(release, true)
        take!(started)
        put!(release, true)
        completed = fetch(installed)
        @test last(fetch(first).history).content == "original provider"
        @test last(fetch(queued).history).content == "original provider"
        @test last(completed.history).content == "replacement provider"
        @test length(completed.history) == 6
        @test hoststate(host).agent.plugins.logging === agent.plugins.logging
        @test hoststate(host).agent.plugins.journal === agent.plugins.journal
    end
end

@testset "A running input task accepts newly defined plugins" begin
    mktempdir() do directory
        agent = Scenarios.fixture(directory)
        host = Host(agent; session=Session(:definitions))
        input, handles, entered = Channel{String}(1), Channel{RunHandle}(1), Channel{Bool}(1)
        logged = Channel{Symbol}(Inf)
        consumer = Threads.@spawn begin
            put!(entered, true)
            for text in input
                put!(handles, submit(host, text))
                put!(handles, spawnrun(hoststate(host).agent, Session(:direct), UserMessage(text)))
            end
        end
        bind(handles, consumer)
        take!(entered)
        callbacks = Core.eval(@__MODULE__, :((; provider=(request, emit) -> JuliaForever5.FinalResponse("newly defined provider"), logging=notice -> put!($logged, notice.kind), commands=text -> (; name=:submit, argument=String(text)))))
        JuliaForever5.install!(host, AgentSpec(merge(agent.plugins, callbacks), agent.settings))
        put!(input, "Run the newly installed functions")
        handle = take!(handles)
        direct = take!(handles)
        completed = fetch(handle)
        standalone = fetch(direct)
        close(input)
        wait(consumer)
        @test last(completed.history).content == "newly defined provider"
        @test last(standalone.history).content == "newly defined provider"
        @test take!(logged) === :started
        @test handle.session === :definitions
        @test activesession(host).history === completed.history
    end
end
