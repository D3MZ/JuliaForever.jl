using Test, JuliaForever5

function cliagent(provider)
    plugins = (; policy=nextactions, context=identity, provider, authentication=Returns(()), tools=toolplan,
        journal=MemoryJournal(), logging=Returns(nothing), skills=Returns(()), usage, limits, commands=command, spawn=spawnplan)
    AgentSpec(plugins, JuliaForever5.settingsconfiguration(JuliaForever5.defaultconfiguration(Dict{String,String}())))
end

@testset "CLI serializes concurrent streams before completion" begin
    entered, release = Channel{String}(2), Channel{Nothing}(2)
    provider = (request, emit) -> begin
        prompt = last(filter(event -> event isa UserMessage, request.history)).content
        emit(StreamDelta(:text, prompt))
        put!(entered, prompt)
        take!(release)
        FinalResponse(prompt)
    end
    agent = cliagent(provider)
    output = Base.BufferStream()
    launcher = launchcli(line -> spawnrun(agent, Session(Symbol(line)), UserMessage(line)); input=IOBuffer("first\nsecond\n"), output)
    observed = Threads.@spawn begin
        notices = Any[]
        for line in eachline(output)
            push!(notices, JuliaForever5.JSON.parse(line))
            count(notice -> notice["kind"] == "delta", notices) == 2 && break
        end
        notices
    end
    @test Set((take!(entered), take!(entered))) == Set(("first", "second"))
    try
        @test timedwait(() -> istaskdone(observed), 10) == :ok
        @test !istaskdone(launcher)
    finally
        foreach(_ -> put!(release, nothing), 1:2)
    end
    wait(launcher)
    close(output)
    notices = vcat(fetch(observed), JuliaForever5.JSON.parse.(readlines(output)))
    @test count(notice -> notice["kind"] == "started", notices) == 2
    @test count(notice -> notice["kind"] == "finished", notices) == 2
end

@testset "CLI waits for children in both event modes" begin
    for globalstream in (false, true)
        entered, release = Channel{Nothing}(1), Channel{Nothing}(1)
        provider = (request, emit) -> begin
            prompt = first(filter(event -> event isa UserMessage, request.history)).content
            if prompt == "child"
                put!(entered, nothing)
                take!(release)
                return FinalResponse("child finished")
            end
            any(event -> event isa ToolsCompleted, request.history) && return FinalResponse("parent finished")
            ToolRequests((ToolCall(:spawn, :spawn, (; name="child", prompt="child")),))
        end
        agent = cliagent(provider)
        host = Host(agent)
        submitted = Channel{RunHandle}(1)
        submitline = line -> begin
            handle = submit(host, UserMessage(line))
            put!(submitted, handle)
            handle
        end
        output = IOBuffer()
        launcher = launchcli(submitline; input=IOBuffer("parent\n"), output, events=globalstream ? host.events : nothing)
        parent = take!(submitted)
        take!(entered)
        wait(parent)
        @test !istaskdone(launcher)
        put!(release, nothing)
        @test timedwait(() -> istaskdone(launcher), 10) == :ok
        wait(launcher)
        notices = JuliaForever5.JSON.parse.(split(chomp(String(take!(output))), '\n'))
        @test Set(notice["run"] for notice in notices if notice["kind"] == "finished") == Set((string(parent.id), "child"))
        @test isopen(host.events)
        close(host.events)
        close(host.state)
        close(host.registry)
    end
end

@testset "CLI propagates closure of an unfinished event stream" begin
    entered, release = Channel{Nothing}(1), Channel{Nothing}(1)
    agent = cliagent((request, emit) -> begin
        put!(entered, nothing)
        take!(release)
        FinalResponse("finished")
    end)
    handle = spawnrun(agent, Session(:unfinished), UserMessage("wait"))
    take!(entered)
    events = Channel{Notice}(1)
    put!(events, Notice(:unfinished, handle.id, :started, handle))
    close(events)
    launcher = launchcli(Returns(handle); input=IOBuffer("run\n"), output=IOBuffer(), events)
    try
        @test timedwait(() -> istaskdone(launcher), 10) == :ok
        @test_throws TaskFailedException wait(launcher)
    finally
        put!(release, nothing)
        wait(handle)
    end
end
