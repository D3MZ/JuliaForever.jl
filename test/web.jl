using Test
import Cordis, HTTP, JSON

function webfixture(; provider=(request, emit) -> FinalResponse("Web response"))
    plugins = merge(baseplugins(), (; provider, journal=MemoryJournal(), logging=Returns(nothing)))
    Host(AgentSpec(; plugins, settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none)))))
end

@testset "Component discovery and functional enable state" begin
    host = webfixture()
    controller = ComponentController(host)
    before = hoststate(host).agent.plugins
    originaltools = hoststate(host).agent.settings.tools
    catalogue = componentcatalog(controller)
    @test Set(Symbol(entry.id) for entry in catalogue.components) == Set(keys(before))
    @test length(catalogue.components) == 20
    @test webstate(controller).active == "main"
    @test only(webstate(controller).sessions).title == "main"

    setcomponent!(controller, :shell, false)
    disabled = hoststate(host).agent
    @test disabled.plugins.shell((;)) == (unavailable=true, component="shell", message="shell is disabled for this run.")
    @test :shell ∉ keys(disabled.settings.tools)
    @test !only(filter(entry -> entry.id == "shell", componentcatalog(controller).components)).enabled
    @test all(disabled.plugins[name] === before[name] for name in keys(before) if name !== :shell)
    @test Cordis.lookup(Cordis.Context(host.registry.runtime), :shell) === disabled.plugins.shell
    @test webstate(controller).tools == toolcatalog(disabled.settings.tools)

    setcomponent!(controller, :shell, true)
    @test hoststate(host).agent.plugins.shell === before.shell
    @test hoststate(host).agent.settings.tools.shell === originaltools.shell
    @test :shell ∈ keys(hoststate(host).agent.settings.tools)
    @test all(entry.enabled for entry in componentcatalog(controller).components)
    @test_throws ArgumentError setcomponent!(controller, :provider, false)
    @test hoststate(host).agent.plugins.provider === before.provider

    inspector = request -> 42
    updateplugins!(host.registry, (; inspector))
    @test "inspector" ∈ getproperty.(componentcatalog(controller).components, :id)
    @test hoststate(host).agent.plugins.inspector === inspector
    setcomponent!(controller, :inspector, false)
    @test hoststate(host).agent.plugins.inspector((;)).unavailable
    setcomponent!(controller, :inspector, true)
    @test hoststate(host).agent.plugins.inspector((;)) == 42
    @test all(fiber -> isempty(fiber.dependencies), Cordis.active(host.registry.runtime))
    close(host.events)
end

@testset "Registry and host replacements preserve independent changes" begin
    host = webfixture()
    controller = ComponentController(host)
    componentcatalog(controller)
    previous = hoststate(host).agent
    replacement = (request, emit) -> FinalResponse("Installed outside web")
    install!(host, AgentSpec(merge(previous.plugins, (; provider=replacement)), previous.settings))
    updateplugins!(host.registry, (; inspector=Returns(42)))
    componentcatalog(controller)
    @test hoststate(host).agent.plugins.provider === replacement
    @test Cordis.lookup(Cordis.Context(host.registry.runtime), :provider) === replacement
    @test hoststate(host).agent.plugins.inspector((;)) == 42
    stable = pluginprofile(host.registry).generation
    componentcatalog(controller)
    @test pluginprofile(host.registry).generation == stable

    setcomponent!(controller, :shell, false)
    shell = Returns("Registered replacement")
    updateplugins!(host.registry, (; shell))
    @test only(filter(entry -> entry.id == "shell", componentcatalog(controller).components)).enabled
    @test hoststate(host).agent.plugins.shell === shell
    @test :shell ∈ keys(hoststate(host).agent.settings.tools)

    state = hoststate(host)
    tools = (; (name => tool for (name, tool) in pairs(state.agent.settings.tools) if name !== :read)...)
    install!(host, AgentSpec(state.agent.plugins, merge(state.agent.settings, (; tools))))
    componentcatalog(controller)
    @test :read ∉ keys(hoststate(host).agent.settings.tools)
    close(host.events)
end

@testset "Component changes preserve captured run profiles" begin
    entered, release = Channel{Bool}(Inf), Channel{Bool}(Inf)
    provider = (request, emit) -> begin
        put!(entered, true)
        take!(release)
        FinalResponse(join(string.(getproperty.(request.tools, :name)), ","))
    end
    host = webfixture(; provider)
    controller = ComponentController(host)
    original = submit(host, "Before disabling shell")
    take!(entered)
    setcomponent!(controller, :shell, false)
    subsequent = submit(host, "After disabling shell")
    put!(release, true)
    @test occursin("shell", last(fetch(original).history).content)
    take!(entered)
    put!(release, true)
    @test !occursin("shell", last(fetch(subsequent).history).content)
    close(host.events)
end

@testset "Web state, mutations, and HTTP boundaries" begin
    host = webfixture()
    controller = ComponentController(host)
    server = serveweb(host; controller, port=0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    state = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test state["active"] == "main"
    @test length(state["components"]) == 20
    @test state["cursor"] == 0
    @test !occursin("authentication", JSON.json(state["model"]))
    response = HTTP.post(endpoint * "/components/shell"; body="{\"enabled\":false}", proxy=nothing)
    @test response.status == 200
    @test :shell ∉ keys(hoststate(host).agent.settings.tools)
    @test !only(filter(entry -> entry["id"] == "shell", JSON.parse(String(response.body))["components"]))["enabled"]
    @test HTTP.post(endpoint * "/components/provider"; body="{\"enabled\":false}", proxy=nothing, status_exception=false).status == 409
    @test HTTP.post(endpoint * "/components/missing"; body="{\"enabled\":true}", proxy=nothing, status_exception=false).status == 404
    @test HTTP.post(endpoint * "/components/shell"; body="{\"enabled\":\"yes\"}", proxy=nothing, status_exception=false).status == 400
    @test HTTP.post(endpoint * "/components/shell"; body="{invalid", proxy=nothing, status_exception=false).status == 400
    @test HTTP.post(endpoint * "/runs"; body=" ", proxy=nothing, status_exception=false).status == 400
    @test HTTP.post(endpoint * "/runs"; body="/switch missing", proxy=nothing, status_exception=false).status == 400
    @test HTTP.post(endpoint * "/runs"; body="/new main", proxy=nothing, status_exception=false).status == 400
    @test activesession(host).id === :main
    @test HTTP.post(endpoint * "/runs"; headers=["Origin" => "https://example.com"], body="Must not submit", proxy=nothing, status_exception=false).status == 403
    @test HTTP.get(endpoint * "/state"; headers=["Host" => "example.com"], proxy=nothing, status_exception=false).status == 403
    @test HTTP.post(endpoint * "/runs"; headers=["Host" => "example.com", "Origin" => "http://example.com"], body="Must not submit", proxy=nothing, status_exception=false).status == 403
    @test HTTP.get(endpoint * "/events/-1"; proxy=nothing, status_exception=false).status == 400
    @test HTTP.get(endpoint * "/events/not-a-number"; proxy=nothing, status_exception=false).status == 400
    @test HTTP.get(endpoint * "/runs/missing"; proxy=nothing, status_exception=false).status == 404
    @test HTTP.get(endpoint * "/not-a-route"; proxy=nothing, status_exception=false).status == 404

    submitted = HTTP.post(endpoint * "/runs"; body="Hello from the browser", proxy=nothing)
    @test submitted.status == 202
    fetch(hoststate(host).runs.main)
    snapshot = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test only(snapshot["sessions"])["title"] == "Hello from the browser"
    @test last(only(snapshot["sessions"])["events"])["content"] == "Web response"
    @test isready(host.events)
    @test length(hoststate(host).observers) == 1
    close(server)
    @test Base.timedwait(() -> isempty(hoststate(host).observers), 5) == :ok
    close(host.events)
end

@testset "Web reload retains live text and accepts newly defined callbacks" begin
    entered, release = Channel{Bool}(1), Channel{Bool}(1)
    provider = (request, emit) -> begin
        emit(StreamDelta(:text, "Visible before reload"))
        put!(entered, true)
        take!(release)
        FinalResponse("Visible before reload and after completion")
    end
    host = webfixture(; provider)
    controller = ComponentController(host)
    server = serveweb(host; controller, port=0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    HTTP.post(endpoint * "/runs"; body="Stream a reply", proxy=nothing)
    take!(entered)
    feed = JSON.parse(String(HTTP.get(endpoint * "/events/0"; proxy=nothing).body))
    while !any(event["kind"] == "delta" for event in feed["events"])
        next = JSON.parse(String(HTTP.get(endpoint * "/events/$(feed["next"])?wait=true"; proxy=nothing).body))
        append!(feed["events"], next["events"])
        feed["next"] = next["next"]
    end
    @test any(event["kind"] == "usage" && event["value"] isa AbstractDict for event in feed["events"])
    @test any(event["kind"] == "delta" for event in feed["events"])
    state = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test only(state["sessions"])["streaming"] == "Visible before reload"
    @test state["cursor"] == feed["next"]
    @test isempty(JSON.parse(String(HTTP.get(endpoint * "/events/$(state["cursor"])"; proxy=nothing).body))["events"])
    HTTP.post(endpoint * "/runs"; headers=["X-JuliaForever-Session" => "main"], body="/switch main", proxy=nothing)
    selected = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test only(selected["sessions"])["streaming"] == "Visible before reload"
    replacement = Core.eval(Main, :(request -> (input=17, output=1, cached=0, reasoning=0, cost=nothing)))
    agent = hoststate(host).agent
    install!(host, AgentSpec(merge(agent.plugins, (; usage=replacement)), agent.settings))
    refreshed = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test only(refreshed["sessions"])["usage"]["input"] == 17
    put!(release, true)
    fetch(hoststate(host).runs.main)
    completed = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test only(completed["sessions"])["streaming"] == ""
    @test last(only(completed["sessions"])["events"])["content"] == "Visible before reload and after completion"
    close(server)
    close(host.events)
end

@testset "Web cursor waiting and independent browser readers" begin
    interface = JuliaForever5.WebInterface(Returns("Accepted"))
    server = HTTP.serve!(request -> JuliaForever5.webresponse(interface, request), "127.0.0.1", 0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    waiting = Threads.@spawn HTTP.get(endpoint * "/events/0?wait=true"; proxy=nothing)
    JuliaForever5.webappend(interface, (; kind="status", value="Changed"))
    firstfeed = JSON.parse(String(fetch(waiting).body))
    secondfeed = JSON.parse(String(HTTP.get(endpoint * "/events/0"; proxy=nothing).body))
    @test firstfeed == secondfeed
    @test firstfeed["next"] == 1
    @test only(firstfeed["events"])["value"] == "Changed"
    legacy = HTTP.post(endpoint * "/runs"; headers=["X-JuliaForever-Session" => "main"], body="Legacy callback", proxy=nothing)
    @test legacy.status == 202
    @test HTTP.get(endpoint * "/state"; headers=["X-JuliaForever-Session" => "main"], proxy=nothing).status == 200
    close(server)
end

@testset "The host entry point executes the installed web component" begin
    called = Channel{Bool}(1)
    replacement = (submit; options...) -> begin
        put!(called, true)
        serveweb(submit; options...)
    end
    host = webfixture()
    original = hoststate(host).agent
    install!(host, AgentSpec(merge(original.plugins, (; web=replacement)), original.settings))
    server = serveweb(host; port=0)
    @test take!(called)
    @test hoststate(host).agent.plugins.terminal === original.plugins.terminal
    @test hoststate(host).agent.plugins.cli === original.plugins.cli
    @test HTTP.get("http://127.0.0.1:$(HTTP.port(server))/state"; proxy=nothing).status == 200
    close(server)
    close(host.events)
end

@testset "Browser selection is independent from terminal and other tabs" begin
    host = webfixture()
    submit(host, "/new browser")
    submit(host, "/new second")
    submit(host, "/switch main")
    server = serveweb(host; port=0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    browser = ["X-JuliaForever-Session" => "browser"]
    second = ["X-JuliaForever-Session" => "second"]
    firstrequest = JSON.parse(String(HTTP.post(endpoint * "/runs"; headers=browser, body="First tab", proxy=nothing).body))
    secondrequest = JSON.parse(String(HTTP.post(endpoint * "/runs"; headers=second, body="Second tab", proxy=nothing).body))
    @test firstrequest["session"] == "browser"
    @test secondrequest["session"] == "second"
    @test activesession(host).id === :main
    fetch(hoststate(host).runs.browser)
    fetch(hoststate(host).runs.second)
    @test first(hoststate(host).sessions.browser.history).content == "First tab"
    @test first(hoststate(host).sessions.second.history).content == "Second tab"
    @test JSON.parse(String(HTTP.get(endpoint * "/state"; headers=browser, proxy=nothing).body))["active"] == "browser"
    @test JSON.parse(String(HTTP.get(endpoint * "/state"; headers=second, proxy=nothing).body))["active"] == "second"
    switched = JSON.parse(String(HTTP.post(endpoint * "/runs"; headers=browser, body="/switch second", proxy=nothing).body))
    @test switched["session"] == "second"
    @test activesession(host).id === :main
    created = JSON.parse(String(HTTP.post(endpoint * "/runs"; headers=browser, body="/new third", proxy=nothing).body))
    @test created["session"] == "third"
    @test activesession(host).id === :main
    @test HTTP.post(endpoint * "/runs"; headers=["X-JuliaForever-Session" => "missing"], body="No session", proxy=nothing, status_exception=false).status == 400
    @test HTTP.post(endpoint * "/runs"; headers=browser, body="/switch missing", proxy=nothing, status_exception=false).status == 400
    @test activesession(host).id === :main
    direct = submit(host, :browser, "Targeted host submission")
    @test direct.session === :browser
    @test activesession(host).id === :main
    fetch(direct)
    close(server)
    close(host.events)
end

@testset "Queued turns retain the currently executing stream on reload" begin
    entered, release = Channel{Bool}(Inf), Channel{Bool}(Inf)
    provider = (request, emit) -> begin
        emit(StreamDelta(:text, "Partial current response"))
        put!(entered, true)
        take!(release)
        FinalResponse("Completed response")
    end
    host = webfixture(; provider)
    server = serveweb(host; port=0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    current = submit(host, "First turn")
    take!(entered)
    queued = submit(host, "Queued turn")
    feed = JSON.parse(String(HTTP.get(endpoint * "/events/0"; proxy=nothing).body))
    while !any(event["kind"] == "delta" for event in feed["events"])
        next = JSON.parse(String(HTTP.get(endpoint * "/events/$(feed["next"])?wait=true"; proxy=nothing).body))
        append!(feed["events"], next["events"])
        feed["next"] = next["next"]
    end
    state = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test hoststate(host).runs.main === queued
    @test only(state["sessions"])["run"] == string(current.id)
    @test only(state["sessions"])["streaming"] == "Partial current response"
    put!(release, true)
    fetch(current)
    take!(entered)
    put!(release, true)
    fetch(queued)
    close(server)
    close(host.events)
end

@testset "Julia renders views, filters, and new session names" begin
    host = webfixture()
    server = serveweb(host; port=0)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    page = String(HTTP.get(endpoint; proxy=nothing).body)
    @test occursin("<svg", page)
    @test !isfile(joinpath(@__DIR__, "..", "src", "plugins", "web", "index.html"))
    view = JSON.parse(String(HTTP.get(endpoint * "/view"; proxy=nothing).body))
    @test view["active"] == "main"
    @test !view["running"]
    @test view["empty"]
    @test isempty(view["notices"])
    @test haskey(view["patches"], "messages")
    @test occursin("data-component='shell'", view["patches"]["component-list"])
    filtered = JSON.parse(String(HTTP.get(endpoint * "/view?components=Julia+workspace&commands=model"; proxy=nothing).body))
    @test occursin("Julia workspace", filtered["patches"]["component-list"])
    @test !occursin("data-component='shell'", filtered["patches"]["component-list"])
    @test occursin("/model", filtered["patches"]["command-list"])
    @test !occursin("/fork", filtered["patches"]["command-list"])
    @test HTTP.get(endpoint * "/view/not-a-cursor"; proxy=nothing, status_exception=false).status == 400
    @test HTTP.get(endpoint * "/view/-1"; proxy=nothing, status_exception=false).status == 400
    selected = ["X-JuliaForever-Session" => "main"]
    firstcreated = JSON.parse(String(HTTP.post(endpoint * "/runs"; headers=selected, body="/new", proxy=nothing).body))
    secondcreated = JSON.parse(String(HTTP.post(endpoint * "/runs"; headers=selected, body="/new", proxy=nothing).body))
    @test firstcreated["session"] != secondcreated["session"]
    @test haskey(hoststate(host).sessions, Symbol(firstcreated["session"]))
    @test activesession(host).id === :main
    cursor = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))["cursor"]
    waiting = Threads.@spawn HTTP.get(endpoint * "/view/$cursor?wait=true"; proxy=nothing)
    HTTP.post(endpoint * "/runs"; headers=selected, body="/help", proxy=nothing)
    changed = JSON.parse(String(fetch(waiting).body))
    @test changed["cursor"] > cursor
    @test any(occursin("/new", notice) for notice in changed["notices"])
    close(server)
    close(host.events)
end

@testset "Julia projections render legacy callback streams" begin
    interface = JuliaForever5.WebInterface(Returns("Accepted"))
    server = HTTP.serve!(request -> JuliaForever5.webresponse(interface, request), "127.0.0.1", 0; invokelatest=true)
    endpoint = "http://127.0.0.1:$(HTTP.port(server))"
    initial = Session(:legacy, (UserMessage("Legacy question"),))
    JuliaForever5.webappend(interface, (; session="legacy", run="legacyrun", kind="commit", value=jsonview(initial)))
    JuliaForever5.webappend(interface, (; session="legacy", run="legacyrun", kind="delta", value=(kind="text", text="Legacy partial")))
    JuliaForever5.webappend(interface, (; session="legacy", run="legacyrun", kind="usage", value=(input=17, output=3, cached=0, reasoning=0, cost=nothing)))
    snapshot = JSON.parse(String(HTTP.get(endpoint * "/state"; proxy=nothing).body))
    @test snapshot["active"] == "legacy"
    @test only(snapshot["sessions"])["streaming"] == "Legacy partial"
    @test only(snapshot["sessions"])["usage"]["input"] == 17
    view = JSON.parse(String(HTTP.get(endpoint * "/view"; proxy=nothing).body))
    @test view["running"]
    @test occursin("Legacy question", view["patches"]["messages"])
    @test occursin("Legacy partial", join(values(view["patches"])))
    finished = appendhistory(initial, (FinalResponse("Legacy complete"),))
    @test typeof(jsonview(initial).events) === typeof(jsonview(finished).events)
    JuliaForever5.webappend(interface, (; session="legacy", run="legacyrun", kind="finished", value=jsonview(finished)))
    completed = JSON.parse(String(HTTP.get(endpoint * "/view"; proxy=nothing).body))
    @test !completed["running"]
    @test occursin("Legacy complete", completed["patches"]["messages"])
    @test !occursin("Legacy partial", join(values(completed["patches"])))
    close(server)
end

@testset "Finished projections precede task return without losing queued work" begin
    entered, providerrelease = Channel{Bool}(Inf), Channel{Bool}(Inf)
    finished, taskrelease = Channel{Symbol}(Inf), Channel{Bool}(Inf)
    provider = (request, emit) -> begin
        put!(entered, true)
        take!(providerrelease)
        FinalResponse("Finished before the task returns")
    end
    host = webfixture(; provider)
    controller = ComponentController(host)
    interface = JuliaForever5.WebInterface(Returns(nothing); snapshot=() -> webstate(controller), catalogue=() -> componentcatalog(controller))
    observe = notice -> begin
        JuliaForever5.observehost(host, notice)
        JuliaForever5.webrecord(interface, notice)
        notice.kind === :finished && (put!(finished, notice.run); take!(taskrelease))
    end
    JuliaForever5.loadwebviews!()

    completed = spawnrun(hoststate(host).agent, activesession(host), UserMessage("Complete"); observe)
    take!(entered)
    put!(providerrelease, true)
    @test take!(finished) === completed.id
    @test !istaskdone(completed.task)
    @test only(webstate(controller).sessions).status == "Running"
    snapshot = JuliaForever5.websnapshot(interface)
    @test only(snapshot.sessions).status == "Complete"
    @test !Base.invokelatest(JuliaForever5.webviews, snapshot).running
    put!(taskrelease, true)
    fetch(completed)

    stopped = spawnrun(hoststate(host).agent, activesession(host), UserMessage("Stop"); observe)
    take!(entered)
    stop!(stopped)
    put!(providerrelease, true)
    @test take!(finished) === stopped.id
    @test !istaskdone(stopped.task)
    @test only(webstate(controller).sessions).status == "Stopping"
    snapshot = JuliaForever5.websnapshot(interface)
    @test only(snapshot.sessions).status == "Stopped"
    @test !Base.invokelatest(JuliaForever5.webviews, snapshot).running
    put!(taskrelease, true)
    fetch(stopped)

    current = spawnrun(hoststate(host).agent, activesession(host), UserMessage("Current"); observe)
    take!(entered)
    queued = spawnrun(hoststate(host).agent, current, UserMessage("Queued"); observe)
    put!(providerrelease, true)
    @test take!(finished) === current.id
    @test !istaskdone(current.task)
    @test !istaskdone(queued.task)
    snapshot = JuliaForever5.websnapshot(interface)
    @test only(snapshot.sessions).status == "Queued"
    @test Base.invokelatest(JuliaForever5.webviews, snapshot).running
    @test JuliaForever5.webstatus((run=string(current.id), status="Complete"), (run=string(queued.id), status="Running")) == "Running"
    put!(taskrelease, true)
    fetch(current)
    take!(entered)
    @test only(JuliaForever5.websnapshot(interface).sessions).status == "Running"
    put!(providerrelease, true)
    @test take!(finished) === queued.id
    @test only(JuliaForever5.websnapshot(interface).sessions).status == "Complete"
    put!(taskrelease, true)
    fetch(queued)
    close(host.events)
end

@testset "Late web attachment retains unseen queued runs" begin
    entered, providerrelease = Channel{Bool}(Inf), Channel{Bool}(Inf)
    finished, taskrelease = Channel{Symbol}(Inf), Channel{Bool}(Inf)
    provider = (request, emit) -> begin
        put!(entered, true)
        take!(providerrelease)
        FinalResponse("A response after web attachment")
    end
    host = webfixture(; provider)
    controller = ComponentController(host)
    attached = Ref{Any}(nothing)
    observe = notice -> begin
        JuliaForever5.observehost(host, notice)
        attached[] === nothing || JuliaForever5.webrecord(attached[], notice)
        notice.kind === :finished && (put!(finished, notice.run); take!(taskrelease))
    end
    current = spawnrun(hoststate(host).agent, activesession(host), UserMessage("Already running"); observe)
    take!(entered)
    queued = spawnrun(hoststate(host).agent, current, UserMessage("Already queued"); observe)
    @test only(webstate(controller).sessions).pending == (string(current.id), string(queued.id))
    interface = JuliaForever5.WebInterface(Returns(nothing); snapshot=() -> webstate(controller), catalogue=() -> componentcatalog(controller))
    attached[] = interface
    @test isempty(interface.feed)
    put!(providerrelease, true)
    @test take!(finished) === current.id
    @test !istaskdone(current.task)
    @test !istaskdone(queued.task)
    @test interface.projections["main"].pending === ()
    snapshot = JuliaForever5.websnapshot(interface)
    @test only(snapshot.sessions).status == "Queued"
    @test Base.invokelatest(JuliaForever5.webviews, snapshot).running
    put!(taskrelease, true)
    fetch(current)
    take!(entered)
    @test only(JuliaForever5.websnapshot(interface).sessions).status == "Running"
    stop!(queued)
    put!(providerrelease, true)
    @test take!(finished) === queued.id
    @test !istaskdone(queued.task)
    snapshot = JuliaForever5.websnapshot(interface)
    @test only(snapshot.sessions).status == "Stopped"
    @test !Base.invokelatest(JuliaForever5.webviews, snapshot).running
    put!(taskrelease, true)
    fetch(queued)
    close(host.events)
end
