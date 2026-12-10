using Test, JuliaForever5, HTTP

struct VoiceChannelSocket
    incoming::Channel{String}
    outgoing::Channel{String}
end
VoiceChannelSocket() = VoiceChannelSocket(Channel{String}(16), Channel{String}(16))
Base.iterate(socket::VoiceChannelSocket, state...) = iterate(socket.incoming, state...)
Base.close(socket::VoiceChannelSocket) = close(socket.incoming)
HTTP.WebSockets.isclosed(socket::VoiceChannelSocket) = !isopen(socket.incoming)
HTTP.WebSockets.send(socket::VoiceChannelSocket, message) = put!(socket.outgoing, message)

@testset "Codex voice starts once and cancellation closes its stream" begin
    socket = VoiceChannelSocket()
    for event in ((type="session.started",), (type="session.updated",),
        (type="turn.done", turn=(role="assistant", transcript="hello")), (type="session.closed",))
        put!(socket.incoming, JuliaForever5.JSON.json(event))
    end
    ready, captions = Channel{Nothing}(2), Channel{Tuple{String,String}}(2)
    JuliaForever5.codexvoicestream(socket, (role, text) -> put!(captions, (role, text)), () -> put!(ready, nothing), Returns(true))
    @test take!(ready) === nothing && !isready(ready)
    @test take!(captions) == ("Julia", "hello")
    close(socket)
    @test_throws JuliaForever5.CodexError JuliaForever5.codexvoicestream(socket, Returns(nothing), Returns(nothing), Returns(true))

    cancelled, socket = Channel{Nothing}(0), VoiceChannelSocket()
    task = Threads.@spawn JuliaForever5.codexvoicestream(socket, Returns(nothing), Returns(nothing), () -> isopen(cancelled))
    close(cancelled)
    try
        @test timedwait(() -> istaskdone(task), 5) === :ok
        @test HTTP.WebSockets.isclosed(socket)
        @test isready(socket.outgoing) && JuliaForever5.jsoninput(take!(socket.outgoing)).type == "session.close"
    finally
        close(socket)
    end
    @test fetch(task) === nothing
end

@testset "Concurrent web publications and long polling" begin
    interface = JuliaForever5.Web(identity)
    start = Channel{Nothing}(1)
    writers = [Threads.@spawn begin
        fetch(start)
        JuliaForever5.webtrack(interface, string(index))
    end for index in 1:64]
    put!(start, nothing)
    identifiers = fetch.(writers)
    batch = JuliaForever5.webwait(interface, 0, false)
    @test batch.cursor == 64
    @test Set(event.run for event in batch.events) == Set(identifiers)
    @test all(identifier -> JuliaForever5.webresponse(interface, HTTP.Request("GET", "/runs/$identifier")).status == 200, identifiers)

    readers = [Threads.@spawn JuliaForever5.webwait(interface, batch.cursor, true; timeout=5) for _ in 1:16]
    JuliaForever5.webtrack(interface, "wake every reader")
    replies = fetch.(readers)
    @test all(reply -> reply.cursor == 65 && only(reply.events).value == "wake every reader", replies)
    @test JuliaForever5.request(state -> !isready(state.changed[]), interface.state)

    timed = JuliaForever5.webwait(interface, 65, true; timeout=0.01)
    @test timed.cursor == 65 && isempty(timed.events)
    @test JuliaForever5.request(state -> !isready(state.changed[]), interface.state)
    @test JuliaForever5.webwait(interface, -1, true) === nothing
    @test JuliaForever5.webwait(interface, 66, false) === nothing

    JuliaForever5.webappend(interface, (; session="main", kind="snapshot", value=(; events=JuliaForever5.JSONEvent[(; type="UserMessage", content="owned")])) )
    escaped = JuliaForever5.webwait(interface, 65, false)
    empty!(only(escaped.events).value.events)
    @test length(only(JuliaForever5.webwait(interface, 65, false).events).value.events) == 1
    close(interface.state)
end

@testset "Web snapshot callbacks and cursors" begin
    reference = Ref{Any}()
    snapshot = () -> begin
        JuliaForever5.webtrack(reference[], "published during snapshot")
        (; active="main", sessions=(), model=(id="", protocol=""), tools=())
    end
    reference[] = JuliaForever5.Web(identity; snapshot)
    rendered = JuliaForever5.websnapshot(reference[])
    @test rendered.cursor == 0
    @test only(JuliaForever5.webwait(reference[], rendered.cursor, false).events).value == "published during snapshot"
    close(reference[].state)
end

@testset "Concurrent invitation redemption" begin
    access = JuliaForever5.WebAccess()
    JuliaForever5.publish!(access, "https://example.test")
    token = last(split(JuliaForever5.weblink(access).url, "access="))
    start = Channel{Nothing}(1)
    redeemers = [Threads.@spawn begin
        fetch(start)
        JuliaForever5.webredeem(access, HTTP.Request("POST", "/access", [], token))
    end for _ in 1:32]
    put!(start, nothing)
    replies = fetch.(redeemers)
    @test count(response -> response.status == 200, replies) == 1
    @test count(response -> response.status == 401, replies) == 31
    @test JuliaForever5.weblink(access) === nothing
    JuliaForever5.issue!(access)
    @test JuliaForever5.weblink(access).url != "https://example.test/#access=$token"
    JuliaForever5.publish!(access, nothing)
    @test JuliaForever5.weblink(access) === nothing
    close(access.invitation)
end

@testset "Workspace ownership and reset generations" begin
    workspace = JuliaForever5.WebWorkspace()
    generation = JuliaForever5.workspacegeneration(workspace, :main)
    screen = JuliaForever5.WebScreen(workspace, :turn, :main, generation, 0, nothing, Returns(nothing))
    @sync for index in 1:64
        Threads.@spawn display(screen, string(index))
    end
    snapshot = JuliaForever5.scene(workspace, :turn)
    @test length(snapshot.inline) == 64
    empty!(snapshot.inline)
    @test length(JuliaForever5.scene(workspace, :turn).inline) == 64
    JuliaForever5.reset!(workspace, :main, (:turn,))
    @test display(screen, "stale").error == "This turn's workspace has been reset."
    @test isempty(JuliaForever5.scene(workspace, :turn).inline)
    @test JuliaForever5.workspacegeneration(workspace, :main) == generation + 1
    current = JuliaForever5.WebScreen(workspace, :turn, :main, generation + 1, 0, nothing, Returns(nothing))
    display(current, :left => "first")
    display(current, :right => "second")
    display(current, :left => "updated")
    panels = JuliaForever5.scene(workspace, :main).panels
    @test first.(panels) == [:left, :right]
    @test last(first(panels)).content == "updated"
    display(current, :left => nothing)
    display(current, :absent => nothing)
    @test first.(JuliaForever5.scene(workspace, :main).panels) == [:right]
    close(workspace)
end

@testset "Concurrent lazy web view loading" begin
    loaders = [Threads.@spawn JuliaForever5.loadwebviews!() for _ in 1:8]
    @test all(isnothing, fetch.(loaders))
    @test occursin("<html", Base.invokelatest(JuliaForever5.webpage, false))
end

@testset "Run endpoints derive notices from the feed" begin
    interface = JuliaForever5.Web(identity; events=Channel{Notice}(1))
    plugins = (; policy=Returns(()), limits=Returns(true), logging=Returns(nothing), journal=MemoryJournal(), skills=Returns(()))
    handle = spawnrun(AgentSpec(plugins, defaultsettings()), Session(:pending))
    identifier = JuliaForever5.webtrack(interface, handle)
    response = JuliaForever5.webresponse(interface, HTTP.Request("GET", "/runs/$identifier"))
    state = JuliaForever5.JSON.parse(String(response.body))
    @test state["done"] == false && isempty(state["events"])
    foreach(notice -> JuliaForever5.webrecord(interface, notice), handle.events)
    response = JuliaForever5.webresponse(interface, HTTP.Request("GET", "/runs/$identifier"))
    state = JuliaForever5.JSON.parse(String(response.body))
    @test state["done"] == true
    @test [event["kind"] for event in state["events"]] == ["started", "account", "finished"]
    @test JuliaForever5.webresponse(interface, HTTP.Request("GET", "/runs/missing")).status == 404
    command = JuliaForever5.webtrack(interface, "complete")
    response = JuliaForever5.webresponse(interface, HTTP.Request("GET", "/runs/$command"))
    state = JuliaForever5.JSON.parse(String(response.body))
    @test state["done"] == true && only(state["events"])["value"] == "complete"
    close(interface.state)
end

@testset "Server callback and HTTP options remain separate" begin
    snapshot = Returns((; active="custom", sessions=(), model=(id="", protocol=""), tools=()))
    server = serveweb(identity; port=0, snapshot, verbose=false)
    try
        response = HTTP.get("http://127.0.0.1:$(HTTP.port(server))/state")
        @test response.status == 200
        @test JuliaForever5.JSON.parse(String(response.body))["active"] == "custom"
    finally
        HTTP.forceclose(server)
    end
end

@testset "Standalone snapshots preserve streamed text and commits" begin
    interface = JuliaForever5.Web(identity)
    event = (; session="main", chat="main", run="stream")
    JuliaForever5.webappend(interface, merge(event, (; kind="started", value=nothing)))
    for text in ("hello ", "世界")
        JuliaForever5.webappend(interface, merge(event, (; kind="delta", value=(; kind="text", text))))
    end
    @test only(JuliaForever5.websnapshot(interface).sessions).streaming == "hello 世界"
    @test only(JuliaForever5.websnapshot(interface).sessions).streaming == "hello 世界"
    JuliaForever5.webappend(interface, merge(event, (; kind="commit", value=(; events=JuliaForever5.JSONEvent[(; type="UserMessage", content="prompt")]))))
    projected = only(JuliaForever5.websnapshot(interface).sessions)
    @test projected.streaming == "" && projected.title == "prompt"
    close(interface.state)
end
