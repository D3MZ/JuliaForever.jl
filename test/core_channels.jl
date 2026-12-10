using Test, JuliaForever5
const JF = JuliaForever5

function coreagent(provider=(request, emit) -> FinalResponse("reply"); additions=(;))
    plugins = merge((; policy=nextactions, context=identity, provider, authentication=Returns(()), tools=toolplan,
        journal=MemoryJournal(), logging=notice -> nothing, skills=Returns(()), usage, limits, configuration,
        keybindings, commands=command, web=Returns(nothing), code=Returns(nothing), spawn=spawnplan), additions)
    AgentSpec(plugins, JF.settingsconfiguration(JF.defaultconfiguration(Dict{String,String}())))
end

function corenotices(events)
    notices = Notice[]
    while isready(events)
        push!(notices, take!(events))
    end
    notices
end

@testset "Host serializes concurrent session and message updates" begin
    host = Host(coreagent(); session=Session(:main, (UserMessage("context"), FinalResponse("context reply"))))
    before = hoststate(host)
    start = Channel{Nothing}(1)
    duplicates = [Threads.@spawn begin
        fetch(start)
        JF.dispatchcommand(host, :main, Val(:new), "same")
    end for _ in 1:24]
    put!(start, nothing)
    outcomes = fetch.(duplicates)
    @test count(value -> value isa Session, outcomes) == 1
    @test count(value -> value isa JF.InvalidCommand, outcomes) == 23

    creations = [Threads.@spawn JF.dispatchcommand(host, :main, Val(:new), "session-$index") for index in 1:24]
    branches = [Threads.@spawn JF.dispatchcommand(host, :main, Val(:fork), "branch-$index 1") for index in 1:24]
    @test all(value -> value isa Session, fetch.(creations))
    @test all(value -> length(value.history) == 1 && only(value.history).content == "context", fetch.(branches))
    @test length(keys(hoststate(host).sessions)) == 50
    @test Tuple(keys(before.sessions)) == (:main,)

    firstobserver, secondobserver = subscribe(host), subscribe(host)
    submissions = [Threads.@spawn submit(host, :main, UserMessage("prompt-$index")) for index in 1:24]
    handles = fetch.(submissions)
    sessions = fetch.(handles)
    state = hoststate(host)
    messageids = Tuple(JF.messageids(state.sessions[:main]))
    @test length(messageids) == 24 && length(unique(messageids)) == 24
    @test all(session -> JF.lastreply(session) == "reply", sessions)
    @test all(handle -> JF.owner(state, handle.session) == :main, handles)
    firstnotices, secondnotices = corenotices(firstobserver), corenotices(secondobserver)
    @test firstnotices == secondnotices
    @test count(notice -> notice.kind == :started, firstnotices) == 24
    @test count(notice -> notice.kind == :finished, firstnotices) == 24
    @test all(handle -> findfirst(notice -> notice.run == handle.id && notice.kind == :started, firstnotices) <
        findfirst(notice -> notice.run == handle.id && notice.kind == :finished, firstnotices), handles)
    unsubscribe!(host, firstobserver)
    fetch(submit(host, :main, UserMessage("after unsubscribe")))
    @test !isopen(firstobserver) && !isready(firstobserver)
    @test count(notice -> notice.kind == :finished, corenotices(secondobserver)) == 1
    unsubscribe!(host, secondobserver)
    close(host.state)
    close(host.registry)
end

@testset "Concurrent registry changes and component toggles" begin
    host = Host(coreagent())
    registry = host.registry
    initial = pluginprofile(registry)
    updates = [Threads.@spawn updateplugins!(registry, (; Symbol("extension-$index") => Returns(index))) for index in 1:32]
    foreach(fetch, updates)
    @test all(index -> pluginprofile(registry).plugins[Symbol("extension-$index")]() == index, 1:32)
    @test pluginprofile(registry).generation == initial.generation + 32
    @test length(initial.plugins) == 16
    @test hoststate(host).agent.plugins === pluginprofile(registry).plugins
    originaltools = hoststate(host).agent.settings.tools
    controller = ComponentController(host)
    names = (:logging, :skills, :usage, :spawn, :code)
    original = pluginvalues(registry, names)
    toggles = [Threads.@spawn begin
        for _ in 1:8
            setcomponent!(controller, name, false)
            yield()
            setcomponent!(controller, name, true)
        end
    end for name in names]
    foreach(fetch, toggles)
    catalogue = componentcatalog(controller)
    @test all(entry -> entry.enabled, catalogue.components)
    @test pluginvalues(registry, names) === original
    @test_throws ArgumentError setcomponent!(controller, :provider, false)
    @test hoststate(host).agent.settings.tools == originaltools
    close(host.state)
    close(registry)
end

@testset "Queued runs preserve concurrent action receipts" begin
    entered, release = Channel{String}(2), Channel{Nothing}(2)
    provider = (request, emit) -> begin
        prompt = last(filter(event -> event isa UserMessage, request.history)).content
        put!(entered, prompt)
        take!(release)
        emit(StreamDelta(:text, prompt))
        FinalResponse(prompt)
    end
    agent = coreagent(provider)
    first = spawnrun(agent, Session(:serial), UserMessage("first"))
    @test take!(entered) == "first"
    second = spawnrun(agent, first, UserMessage("second"))
    @test second.queued
    @test JF.clocktime(second.clock.started) == 0
    writers = [Threads.@spawn put!(first, ActionResult(Symbol("receipt-$index"), index)) for index in 1:64]
    foreach(fetch, writers)
    put!(release, nothing)
    @test take!(entered) == "second"
    put!(release, nothing)
    firstsession, secondsession = fetch(first), fetch(second)
    @test sort([event.value for event in firstsession.history if event isa ActionResult]) == 1:64
    @test sort([event.value for event in secondsession.history if event isa ActionResult]) == 1:64
    @test JF.lastreply(secondsession) == "second"
    @test length(secondsession.history) == length(firstsession.history) + 2
    @test first.inbox === second.inbox
    @test JF.clocktime(first.clock.started) <= JF.clocktime(first.clock.finished) <= JF.clocktime(second.clock.started)
    @test fetch(second.result).status == :complete
end

@testset "Child results, status requests, and automatic receipts" begin
    childready, childrelease = Channel{Nothing}(8), Channel{Nothing}(8)
    parentready, parentrelease = Channel{Nothing}(1), Channel{Nothing}(1)
    provider = (request, emit) -> begin
        prompt = first(filter(event -> event isa UserMessage, request.history)).content
        if prompt == "parent"
            completed = count(event -> event isa ToolsCompleted, request.history)
            if completed == 0
                ToolRequests(Tuple(ToolCall(Symbol("spawn-$index"), :spawn, (; name="child-$index", prompt="child")) for index in 1:8))
            elseif completed == 1
                ToolRequests((ToolCall(:result, :agentresult, (; name="child-1")), ToolCall(:statuses, :agents, (;))))
            else
                put!(parentready, nothing)
                take!(parentrelease)
                FinalResponse("parent done")
            end
        else
            put!(childready, nothing)
            take!(childrelease)
            FinalResponse("child done")
        end
    end
    parent = spawnrun(coreagent(provider), Session(:parent), UserMessage("parent"))
    foreach(_ -> take!(childready), 1:8)
    @test timedwait(() -> JF.request(children -> length(children), parent.children) == 8, 5; pollint=0.001) == :ok
    children = JF.request(children -> collect(values(children)), parent.children)
    @test all(child -> first(child.control) === last(parent.control), children)
    foreach(_ -> put!(childrelease, nothing), children)
    foreach(fetch, children)
    take!(parentready)
    put!(parentrelease, nothing)
    session = fetch(parent)
    receipts = [event for event in session.history if event isa ActionResult]
    @test length(receipts) == 8
    @test all(event -> event.value.status == :complete && event.value.response == "child done", receipts)
    tools = [event for event in session.history if event isa ToolsCompleted]
    @test tools[2].results[1].value.response == "child done"
    @test length(tools[2].results[2].value) == 8
    @test JF.lastreply(session) == "parent done"
end

@testset "Closed control channels cancel the next action and descendants" begin
    entered, release = Channel{Nothing}(2), Channel{Nothing}(2)
    performed = Channel{Nothing}(2)
    probe = ToolSpec(:probe, "test", (;), arguments -> Invocation{:probe}(:run, arguments))
    provider = (request, emit) -> begin
        put!(entered, nothing)
        take!(release)
        ToolRequests((ToolCall(:probe, :probe, (;)),))
    end
    base = coreagent(provider; additions=(probe=request -> put!(performed, nothing),))
    agent = AgentSpec(base.plugins, merge(base.settings, (; tools=(; probe))))
    parent = spawnrun(agent, Session(:parentcancel), UserMessage("parent"))
    child = spawnrun(agent, Session(:childcancel), UserMessage("child"); control=parent.control)
    foreach(_ -> take!(entered), 1:2)
    stop!(parent)
    stop!(parent)
    foreach(_ -> put!(release, nothing), 1:2)
    fetch(parent)
    fetch(child)
    @test !isready(performed)
    @test JF.runstate(parent) == :stopped && JF.runstate(child) == :stopped
    @test fetch(parent.result).status == :stopped && fetch(child.result).status == :stopped
    @test !isopen(first(child.control))
end

@testset "Failed startup hooks release the run task" begin
    for hook in (:logging, :observe)
        created = Channel{RunHandle}(1)
        performed = Channel{Nothing}(1)
        failure = notice -> begin
            notice.kind === :started || return nothing
            put!(created, notice.value)
            error("startup hook failed")
        end
        provider = (request, emit) -> (put!(performed, nothing); FinalResponse("unexpected"))
        agent = coreagent(provider; additions=hook == :logging ? (; logging=failure) : (;))
        observer = hook == :observe ? failure : Returns(nothing)
        @test_throws ErrorException spawnrun(agent, Session(:failedstart), UserMessage("test"); observe=observer)
        handle = take!(created)
        @test timedwait(() -> istaskdone(handle.task), 5; pollint=0.001) == :ok
        @test !isopen(handle.events) && !isopen(handle.result)
        @test !isready(performed)
    end
end

function orphanedhost()
    host = Host(coreagent())
    fetch(submit(host, UserMessage("release the completed host")))
    WeakRef(host.state), host.state.owner
end

@testset "Completed runs release their host owner" begin
    weak, owner = orphanedhost()
    try
        @test timedwait(() -> (GC.gc(); weak.value === nothing && istaskdone(owner)), 5) == :ok
    finally
        weak.value === nothing || close(weak.value)
    end
end
