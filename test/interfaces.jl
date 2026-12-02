using Test
import Tachikoma, HTTP, JSON

@testset "Input and presentation plugins" begin
    @test command("/fork review") == (; name=:fork, argument="review")
    @test command("/switch review") == (; name=:switch, argument="review")
    @test command("Explain this code") == (; name=:submit, argument="Explain this code")
    @test commandcompletions("/mo") == ["/model"]
    @test keycommand(Tachikoma.KeyEvent(:enter)) === :submit
    @test keycommand(Tachikoma.KeyEvent(:escape)) === :cancel
    @test keycommand(Tachikoma.KeyEvent(:ctrl, 'x')) === :copy
    @test keycommand(Tachikoma.KeyEvent(:ctrl_c)) === :clear
    @test keycommand(Tachikoma.KeyEvent(:backtab)) === :thinking
    @test keycommand(Tachikoma.KeyEvent('a')) === :edit
    @test keycommand(Tachikoma.KeyEvent(:ctrl, 'j'), keybindings(((:ctrl, 'j') => :submit,))) === :submit
    @test keycommand(Tachikoma.KeyEvent(:ctrl, 'j'), keybindings(((key="ctrl", character="j", command="submit"),))) === :submit

    session = Session(:interface, (UserMessage("What is 6 × 7?"), ToolRequests((ToolCall(:product, :multiply, (left=6, right=7)),)), ToolsCompleted((ToolResult(:product, 42),)), FinalResponse("42")))
    snapshot = terminalview(session; status="Complete", usage="Input 18 · Output 2")
    @test snapshot.session === :interface
    @test occursin("42", plainview(session))
    @test last(jsonview(session).events).content == "42"
    @test length(session.history) == 4

    model = TerminalModel(Returns(nothing), snapshot)
    backend = terminalbuffer(model; width=100, height=28)
    @test Tachikoma.find_text(backend, "Julia Forever") !== nothing
    @test Tachikoma.find_text(backend, "What is 6 × 7?") !== nothing
    @test Tachikoma.find_text(backend, "multiply") !== nothing
    @test Tachikoma.find_text(backend, "product = 42") === nothing
    @test Tachikoma.find_text(backend, "Complete") !== nothing
    @test Tachikoma.find_text(backend, "Input 18") !== nothing
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'o'))
    @test Tachikoma.find_text(terminalbuffer(model; width=100, height=28), "product = 42") !== nothing
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'o'))
    @test Tachikoma.find_text(terminalbuffer(model; width=100, height=28), "product = 42") === nothing

    mktempdir() do directory
        path = joinpath(directory, "terminal.svg")
        renderterminal(path, snapshot; width=100, height=28)
        @test occursin("<svg", read(path, String))
    end
end

@testset "Displayed shortcuts follow effective key bindings" begin
    bindings = keybindings(((:escape, '\0') => :edit, (:ctrl, 'z') => :cancel))
    submitted = String[]
    model = TerminalModel(text -> (push!(submitted, text); "Accepted"), Session(:bindings); bindings)
    backend = terminalbuffer(model; width=120, height=20)
    @test Tachikoma.find_text(backend, "Ctrl+Z stop") !== nothing
    @test Tachikoma.find_text(backend, "Esc stop") === nothing
    Tachikoma.update!(model, Tachikoma.KeyEvent(:escape))
    @test isempty(submitted)
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'z'))
    @test submitted == ["/cancel"]
    @test JuliaForever5.bindinghints(Dict(reverse(collect(bindings))...)) == JuliaForever5.bindinghints(bindings)
    @test !occursin("stop", JuliaForever5.bindinghints(keybindings(((:escape, '\0') => :edit,))))
end

@testset "Pi and Ghostty shortcuts through the terminal byte decoder" begin
    sent = String[]
    input = IOBuffer(
        "alpha bravo\ebX\ef\x0anext\e[13;2ulast\e[13;2:3u\r" *  # Ghostty Option-arrows, Ctrl+J, Shift+Enter
        "discard this\x03\e[108;5u\x03" *                     # Ctrl+C, Kitty Ctrl+L, Ctrl+C
        "prefixsuffix\x01\ef\x15\x05\r" *                    # Ghostty Cmd+Left, Option+Right, Cmd+Backspace, Cmd+Right
        "left right\e[1;5D\e[1;3CX\r" *                      # Ctrl/Alt-arrow encodings
        "prefix\x01\e[200~pasted\r\n\t/cancel\x03\e[201~\r" * # Bracketed multiline paste stays inert
        "wait\e[13;3u\e[98::98;3;8747u\r" *               # Alt+Enter is inert; Option-produced text is not a word motion
        "/mo\tlocal-id\r\e[Z\e[27u\x04")                    # Complete, think, cancel, Ctrl+D
    screen = IOBuffer()
    capture = Tachikoma.raw_capture_enabled()
    launchterminal(t -> (push!(sent, t); "Accepted"), Session(:keys); input, io=screen, tty_size=(rows=24, cols=120))
    @test sent == ["alpha Xbravo\nnext\nlast", "left rightX", "pasted\n    /cancelprefix", "wait∫", "/model local-id", "/thinking next", "/cancel", "/quit"]
    writes = String(take!(screen))
    @test occursin("\e[?2004h", writes)
    @test occursin("\e[?2004l", writes)
    @test Tachikoma.raw_capture_enabled() == capture
end

@testset "Prompt history, session movement, and hotkeys help" begin
    sent = String[]
    model = TerminalModel(t -> (push!(sent, t); "Accepted"), Session(:apple))
    press(key) = Tachikoma.update!(model, key)
    foreach(c -> press(Tachikoma.KeyEvent(c)), "one")
    press(Tachikoma.KeyEvent(:enter))
    foreach(c -> press(Tachikoma.KeyEvent(c)), "scratch")
    press(Tachikoma.KeyEvent(:up))
    @test Tachikoma.text(model.input) == "one"
    press(Tachikoma.KeyEvent(:down))
    @test Tachikoma.text(model.input) == "scratch"
    put!(model.inbox, Notice(:orange, :child, :finished, Session(:orange)))
    Tachikoma.pre_render!(model)
    press(Tachikoma.KeyEvent(:alt_pagedown))
    press(Tachikoma.KeyEvent(:alt_pageup))
    @test sent == ["one", "/switch orange", "/switch apple"]
    @test Tachikoma.text(model.input) == "scratch"
    press(Tachikoma.KeyEvent(:f1))
    @test Tachikoma.find_text(terminalbuffer(model; width=120, height=28), "Cycle ChatGPT thinking level") !== nothing
    press(Tachikoma.KeyEvent(:escape))
    @test model.hotkeys === nothing
    @test last(sent) == "/switch apple"
    press(Tachikoma.KeyEvent(:ctrl_c))
    @test isempty(Tachikoma.text(model.input)) && !Tachikoma.should_quit(model)
    press(Tachikoma.KeyEvent(:ctrl, 'l'))
    @test Tachikoma.text(model.input) == "/model "
    press(Tachikoma.KeyEvent(:ctrl_c))
    press(Tachikoma.KeyEvent(:ctrl_c))
    @test Tachikoma.should_quit(model)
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
    @test isempty(model.views[:interface].lines)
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
    Tachikoma.update!(model, Tachikoma.KeyEvent(:escape))
    @test last(submitted) == "/cancel"
    @test !Tachikoma.should_quit(model)
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'd'))
    @test Tachikoma.should_quit(model)
end

@testset "Terminal echoes immediately, including a queued follow-up" begin
    mktempdir() do root
        entered, release = Channel{Nothing}(1), Channel{Nothing}(1)
        provider = (request, emit) -> begin
            if last(request.history).content == "First message"
                put!(entered, nothing)
                take!(release)
            end
            FinalResponse("Finished")
        end
        agent = Scenarios.fixture(root; provider)
        host = Host(agent; session=Session(:echo))
        model = TerminalModel(text -> submit(host, text), activesession(host); events=host.events)
        send(text) = (Tachikoma.set_text!(model.input, text); Tachikoma.update!(model, Tachikoma.KeyEvent(:enter)))
        send("First message")
        first = hoststate(host).runs.echo
        try
            @test Tachikoma.find_text(terminalbuffer(model), "❯ First message") !== nothing
            @test model.views[:echo].status == "Running"
            @test timedwait(() -> isready(entered), 10) === :ok
            send("Queued follow-up")
            queued = hoststate(host).runs.echo
            @test !istaskdone(queued.task)
            @test Tachikoma.find_text(terminalbuffer(model), "❯ Queued follow-up") !== nothing
            @test model.views[:echo].status == "Queued"
        finally
            put!(release, nothing)
        end
        second = hoststate(host).runs.echo
        fetch(second)
        notices = length(collect(first.events)) + length(collect(second.events))
        @test timedwait(() -> Base.n_avail(model.inbox) == notices, 10) === :ok
        Tachikoma.pre_render!(model)
        snapshot = model.views[:echo]
        @test isempty(snapshot.outbox)
        @test count(==("❯ First message"), snapshot.lines) == 1
        @test count(==("❯ Queued follow-up"), snapshot.lines) == 1
        @test snapshot.status == "Complete"
        close(host.events)
    end
end

@testset "Background notice bursts yield to input and rendering" begin
    model = TerminalModel(Returns(nothing), Session(:main))
    for i in 1:192
        put!(model.inbox, Notice(:background, :run, :status, string(i)))
    end
    Tachikoma.pre_render!(model)
    @test Tachikoma.has_pending_output(model)
    Tachikoma.update!(model, Tachikoma.KeyEvent('x'))
    @test Tachikoma.text(model.input) == "x"
    while Tachikoma.has_pending_output(model)
        Tachikoma.pre_render!(model)
    end
    @test model.views[:background].status == "192"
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
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl_end))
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
