using Test
import Tachikoma, HTTP, JSON

@testset "Input and presentation plugins" begin
    @test command("/fork review") == (; name=:fork, argument="review")
    @test command("/switch review") == (; name=:switch, argument="review")
    @test command("Explain this code") == (; name=:submit, argument="Explain this code")
    @test commandcompletions("/mo") == ["/model"]
    @test keycommand(Tachikoma.KeyEvent(:enter)) === :submit
    @test keycommand(Tachikoma.KeyEvent(:ctrl, 'x')) === :cancel
    @test keycommand(Tachikoma.KeyEvent('a')) === :edit
    @test keycommand(Tachikoma.KeyEvent(:ctrl, 'j'), keybindings(((:ctrl, 'j') => :submit,))) === :submit
    @test keycommand(Tachikoma.KeyEvent(:ctrl, 'j'), keybindings(((key="ctrl", character="j", command="submit"),))) === :submit

    session = Session(:interface, (UserMessage("What is 6 × 7?"), ToolRequests((ToolCall(:product, :multiply, (left=6, right=7)),)), ToolsCompleted((ToolResult(:product, 42),)), FinalResponse("42")))
    snapshot = terminalview(session; status="Complete", usage="Input 18 · Output 2")
    @test snapshot.session === :interface
    @test occursin("42", plainview(session))
    @test last(jsonview(session).events).content == "42"
    @test length(session.history) == 4

    backend = terminalbuffer(snapshot; width=100, height=28)
    @test Tachikoma.find_text(backend, "Julia Forever") !== nothing
    @test Tachikoma.find_text(backend, "What is 6 × 7?") !== nothing
    @test Tachikoma.find_text(backend, "multiply") !== nothing
    @test Tachikoma.find_text(backend, "product = 42") !== nothing
    @test Tachikoma.find_text(backend, "Complete") !== nothing
    @test Tachikoma.find_text(backend, "Input 18") !== nothing

    mktempdir() do directory
        path = joinpath(directory, "terminal.svg")
        renderterminal(path, snapshot; width=100, height=28)
        @test occursin("<svg", read(path, String))
    end
end

@testset "Displayed shortcuts follow effective key bindings" begin
    bindings = keybindings(((:ctrl, 'x') => :edit, (:ctrl, 'z') => :cancel))
    submitted = String[]
    model = TerminalModel(text -> (push!(submitted, text); "Accepted"), Session(:bindings); bindings)
    backend = terminalbuffer(model; width=120, height=20)
    @test Tachikoma.find_text(backend, "Ctrl+Z stop") !== nothing
    @test Tachikoma.find_text(backend, "Ctrl+X stop") === nothing
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'x'))
    @test isempty(submitted)
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'z'))
    @test submitted == ["/cancel"]
    @test JuliaForever5.bindinghints(Dict(reverse(collect(bindings))...)) == JuliaForever5.bindinghints(bindings)
    @test !occursin("stop", JuliaForever5.bindinghints(keybindings(((:ctrl, 'x') => :edit,))))
end

adapterresponse(event::UserMessage, entered, release) = adapterresponse(Val(Symbol(event.content)), entered, release)
adapterresponse(::Val{:parent}, entered, release) = ToolRequests((ToolCall(:child, :spawn, (name="worker", prompt="child")),))
adapterresponse(::Val{:tree}, entered, release) = ToolRequests((ToolCall(:child, :spawn, (name="worker", prompt="branch")),))
adapterresponse(::Val{:child}, entered, release) = (put!(entered, :child); take!(release); FinalResponse("Child completed later"))
adapterresponse(::Val{:branch}, entered, release) = (put!(entered, :branch); take!(release); ToolRequests((ToolCall(:grandchild, :spawn, (name="grandworker", prompt="grandchild")),)))
adapterresponse(::Val{:grandchild}, entered, release) = (put!(entered, :grandchild); take!(release); FinalResponse("Grandchild completed later"))
adapterresponse(event::ToolsCompleted, entered, release) = FinalResponse("Spawn acknowledged")

function adapterhost()
    entered, release = Channel{Symbol}(Inf), Channel{Bool}(Inf)
    inference = (request, emit) -> adapterresponse(last(request.history), entered, release)
    agent = AgentSpec(; plugins=merge(baseplugins(), (; provider=inference, journal=MemoryJournal(), logging=Returns(nothing))), settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none))))
    (; host=Host(agent), entered, release)
end

@testset "CLI EOF drains children and grandchildren through the shared source" begin
    fixture = adapterhost()
    output = IOBuffer()
    task = launchcli(text -> submit(fixture.host, text); input=IOBuffer("tree\n"), output, events=fixture.host.events)
    @test take!(fixture.entered) === :branch
    parent = hoststate(fixture.host).runs.main
    fetch(parent)
    @test !istaskdone(task)
    put!(fixture.release, true)
    @test take!(fixture.entered) === :grandchild
    fetch(hoststate(fixture.host).runs.worker)
    @test !istaskdone(task)
    put!(fixture.release, true)
    wait(task)
    records = JSON.parse.(split(String(take!(output)), '\n'; keepempty=false))
    @test Set(record["session"] for record in records if record["kind"] == "finished") == Set(["main", "worker", "grandworker"])
    @test length(filter(record -> record["kind"] == "started", records)) == 3
    @test all(Set(keys(record["value"])) == Set(["session", "run"]) for record in records if record["kind"] == "started")
    @test occursin("Grandchild completed later", JSON.json(records))
    @test !isempty(collect(parent.events))
    close(fixture.host.events)
end

@testset "CLI retains the individual RunHandle source" begin
    agent = AgentSpec(; plugins=merge(baseplugins(), (; provider=(request, emit) -> FinalResponse("Individual stream"), journal=MemoryJournal(), logging=Returns(nothing))), settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none))))
    host, output = Host(agent), IOBuffer()
    wait(launchcli(text -> submit(host, text); input=IOBuffer("hello\n"), output))
    records = JSON.parse.(split(String(take!(output)), '\n'; keepempty=false))
    @test last(records)["kind"] == "finished"
    @test occursin("Individual stream", JSON.json(records))
    close(host.events)
end

@testset "Web feed observes late children and controls the selected run" begin
    fixture = adapterhost()
    interface = JuliaForever5.WebInterface(text -> submit(fixture.host, text); events=fixture.host.events)
    reader = JuliaForever5.webobserve(interface, fixture.host.events)
    server = HTTP.serve!(request -> JuliaForever5.webresponse(interface, request), "127.0.0.1", 0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    accepted = JSON.parse(String(HTTP.post(endpoint * "/runs"; body="parent", proxy=nothing).body))
    @test take!(fixture.entered) === :child
    parent = hoststate(fixture.host).runs.main
    fetch(parent)
    child = hoststate(fixture.host).runs.worker
    @test !istaskdone(child.task)
    HTTP.post(endpoint * "/runs"; body="/switch worker", proxy=nothing)
    @test activesession(fixture.host).id === :worker
    resumed = JSON.parse(String(HTTP.post(endpoint * "/runs"; body="/resume worker", proxy=nothing).body))
    @test resumed["session"] == "worker"
    restoration = hoststate(fixture.host).runs.worker
    HTTP.post(endpoint * "/runs"; body="/cancel", proxy=nothing)
    @test !last(child.control)[]
    put!(fixture.release, true)
    fetch(child)
    fetch(restoration)
    close(fixture.host.events)
    wait(reader)

    feed = JSON.parse(String(HTTP.get(endpoint * "/events/0"; proxy=nothing).body))
    @test Set(event["session"] for event in feed["events"] if event["kind"] == "finished") == Set(["main", "worker"])
    @test occursin("Child completed later", JSON.json(feed))
    @test only(filter(event -> event["kind"] == "snapshot", feed["events"]))["session"] == "worker"
    @test all(Set(keys(event["value"])) == Set(["session", "run"]) for event in feed["events"] if event["kind"] == "started")
    tail = JSON.parse(String(HTTP.get(endpoint * "/events/$(feed["next"])"; proxy=nothing).body))
    @test isempty(tail["events"])
    @test tail["next"] == feed["next"]
    parentrecord = JSON.parse(String(HTTP.get(endpoint * "/runs/$(HTTP.escapeuri(accepted["run"]))"; proxy=nothing).body))
    childrecord = JSON.parse(String(HTTP.get(endpoint * "/runs/$(HTTP.escapeuri(string(child.id)))"; proxy=nothing).body))
    @test parentrecord["done"] && childrecord["done"]
    @test last(childrecord["events"])["kind"] == "finished"
    @test !isempty(collect(parent.events))
    close(server)
end

@testset "Tachikoma owns its view mutations" begin
    submitted = String[]
    initial = Session(:interface)
    model = TerminalModel(text -> (push!(submitted, text); "Accepted"), initial)
    Tachikoma.update!(model, Tachikoma.KeyEvent('x'))
    Tachikoma.update!(model, Tachikoma.KeyEvent(:enter))
    @test submitted == ["x"]
    @test Tachikoma.text(model.input) == ""

    commit = Commit(:ui, initial, (UserMessage("Stream this"),))
    put!(model.inbox, Notice(:interface, :ui, :commit, commit))
    put!(model.inbox, Notice(:interface, :ui, :delta, StreamDelta(:text, "First ")))
    put!(model.inbox, Notice(:interface, :ui, :delta, StreamDelta(:text, "second")))
    @test model.views[:interface].lines === ()
    Tachikoma.pre_render!(model)
    @test model.views[:interface].streaming == "First second"
    @test model.views[:interface].status == "Streaming"
    @test !isready(model.inbox)

    child = Session(:child, (UserMessage("Independent"), FinalResponse("Finished")))
    put!(model.inbox, Notice(:child, :childrun, :finished, child))
    Tachikoma.pre_render!(model)
    @test model.selected === :interface
    @test model.views[:child].status == "Complete"
    Tachikoma.update!(model, Tachikoma.KeyEvent(:tab))
    @test model.selected === :child
    @test last(submitted) == "/switch child"
    @test model.views[:child].status == "Complete"
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'x'))
    @test last(submitted) == "/cancel"
    Tachikoma.update!(model, Tachikoma.KeyEvent(:escape))
    @test Tachikoma.should_quit(model)
end

@testset "Transcript follows output and supports native scrolling" begin
    history = (map(index -> UserMessage("Earlier message $index"), Tuple(1:40))..., FinalResponse("Latest completion is visible"))
    model = TerminalModel(Returns(nothing), Session(:long, history))
    backend = Tachikoma.TestBackend(100, 20)
    frame = Tachikoma.Frame(backend.buf, Tachikoma.Rect(1, 1, 100, 20), Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    Tachikoma.view(model, frame)
    @test Tachikoma.find_text(backend, "Latest completion is visible") !== nothing
    @test model.panes[:long].following
    offset = model.panes[:long].offset
    Tachikoma.update!(model, Tachikoma.KeyEvent(:pageup))
    @test model.panes[:long].offset < offset
    @test !model.panes[:long].following
    Tachikoma.update!(model, Tachikoma.KeyEvent(:end_key))
    @test model.panes[:long].following
end

@testset "UI remains responsive while a native task waits" begin
    entered = Channel{Bool}(1)
    release = Channel{Bool}(1)
    inference = (request, emit) -> (put!(entered, true); take!(release); emit(StreamDelta(:text, "Streamed")); FinalResponse("Complete"))
    agent = AgentSpec(; plugins=merge(baseplugins(), (; provider=inference, journal=MemoryJournal(), logging=Returns(nothing))), settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none))))
    host = Host(agent; session=Session(:responsive))
    model = TerminalModel(text -> submit(host, text), activesession(host); events=host.events)
    wakes = Channel{Bool}(Inf)
    Tachikoma.set_wake!(model, () -> put!(wakes, true))
    Tachikoma.update!(model, Tachikoma.KeyEvent('x'))
    Tachikoma.update!(model, Tachikoma.KeyEvent(:enter))
    take!(entered)
    handle = hoststate(host).runs.responsive
    @test !istaskdone(handle.task)
    Tachikoma.update!(model, Tachikoma.KeyEvent('y'))
    @test Tachikoma.text(model.input) == "y"
    put!(release, true)
    finished = fetch(handle)
    notices = collect(handle.events)
    map(_ -> take!(wakes), notices)
    Tachikoma.pre_render!(model)
    @test last(finished.history).content == "Complete"
    @test model.views[:responsive].status == "Complete"
    @test length(filter(notice -> notice.kind === :delta, notices)) == 1
    @test !isready(model.inbox)

    child = Session(:child, (FinalResponse("Child completed later"),))
    put!(host.events, Notice(:child, :childrun, :finished, child))
    take!(wakes)
    Tachikoma.pre_render!(model)
    @test model.views[:child].status == "Complete"
    @test occursin("Child completed later", join(model.views[:child].lines))
    close(host.events)

    localmodel = TerminalModel(Returns(nothing), Session(:previous))
    initial = Session(:local, (UserMessage("Retained context"), FinalResponse("Earlier result")))
    localrun = spawnrun(agent, initial, UserMessage("Local stream"))
    reader = JuliaForever5.attach!(localmodel, localrun)
    @test localmodel.selected === :local
    @test localmodel.views[:local].lines == terminalview(initial).lines
    take!(entered)
    put!(release, true)
    wait(reader)
    Tachikoma.pre_render!(localmodel)
    @test localmodel.views[:local].status == "Complete"
end

@testset "HTTP command and run endpoints" begin
    requests = Channel{String}(Inf)
    server = serveweb(text -> (put!(requests, text); "Accepted: $text"); port=0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    page = HTTP.get(endpoint; proxy=nothing)
    @test page.status == 200
    @test occursin("Julia Forever", String(page.body))
    accepted = HTTP.post(endpoint * "/runs"; body="Run a job", proxy=nothing)
    @test accepted.status == 202
    @test take!(requests) == "Run a job"
    id = JSON.parse(String(accepted.body))["run"]
    status = JSON.parse(String(HTTP.get(endpoint * "/runs/$(HTTP.escapeuri(id))"; proxy=nothing).body))
    @test last(status["events"])["value"] == "Accepted: Run a job"
    close(server)
end
