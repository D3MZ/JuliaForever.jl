@testset "Independent interfaces receive complete host streams" begin
    fixture = adapterhost()
    first = subscribe(fixture.host)
    second = subscribe(fixture.host)
    parent = submit(fixture.host, "parent")
    @test take!(fixture.entered) === :child
    fetch(parent)
    child = hoststate(fixture.host).runs.worker
    @test !istaskdone(child.task)
    put!(fixture.release, true)
    fetch(child)
    unsubscribe!(fixture.host, first)
    unsubscribe!(fixture.host, second)
    close(fixture.host.events)
    streams = map(collect, (first, second, fixture.host.events))
    signatures = map(stream -> map(notice -> (notice.session, notice.run, notice.kind), stream), streams)
    @test signatures[1] == signatures[2] == signatures[3]
    @test Set(notice.session for notice in streams[1] if notice.kind === :finished) == Set((:main, :worker))
    @test isempty(hoststate(fixture.host).observers)
    @test !isempty(collect(parent.events))
end

@testset "Detached observers cannot interrupt a run" begin
    agent = AgentSpec(; plugins=merge(baseplugins(), (; provider=(request, emit) -> FinalResponse("Complete"), journal=MemoryJournal(), logging=Returns(nothing))), settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none))))
    host = Host(agent)
    detached, active = subscribe(host), subscribe(host)
    close(detached)
    completed = fetch(submit(host, "Continue after a reader closes"))
    @test last(completed.history).content == "Complete"
    @test hoststate(host).observers == (active,)
    unsubscribe!(host, active)
    @test last(collect(active)).kind === :finished
    close(host.events)
end
