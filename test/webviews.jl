using Test

JuliaForever5.loadwebviews!()

function webviewfixture()
    usage = (input=18, output=3, cached=4, reasoning=1, cost=nothing)
    parent = (id="main", title="Parent", events=((type="UserMessage", content="Parent task"), (type="FinalResponse", content="Parent-only response")), streaming="", status="Complete", run="parent-run", usage)
    child = (id="worker", title="Child", events=((type="UserMessage", content="Inspect child <workspace>"), (type="ToolRequests", content="julia(code=\"6 * 7\")"), (type="ToolsCompleted", content="answer = 42")), streaming="Child-only <pending> text", status="Streaming", run="child-run", usage)
    components = (
        (id="shell", name="Shell", description="Run workspace commands", category="Tools", enabled=false, required=false, reason="Changes apply to the next run."),
        (id="inspector", name="CPU inspector", description="Inspect samples from an added component", category="Extensions", enabled=true, required=false, reason="Changes apply to the next run."),
        (id="provider", name="Model provider", description="Stream model responses", category="Core", enabled=true, required=true, reason="Required by the active harness."),
    )
    (; active="worker", sessions=(parent, child), components, model=(id="fixture-model", protocol="chat"), cursor=12, generation=3)
end

@testset "Julia renders untrusted conversation content safely" begin
    payload = "<img src=x onerror=alert(1)><script>alert(2)</script>"
    escaped = JuliaForever5.webhtml(payload)
    @test !occursin("<img", escaped)
    @test !occursin("<script", escaped)
    @test occursin("&lt;img", escaped)
    @test occursin("&lt;script", escaped)

    markdown = JuliaForever5.webhtml(JuliaForever5.webmarkdown("# Message\n\n$payload\n\n`<script>inline()</script>`\n\n```julia\n</code><script>fenced()</script>\n```"))
    @test occursin("<h2>", markdown)
    @test occursin("code-block", markdown)
    @test occursin("Copy code", markdown)
    @test occursin("&lt;/code>&lt;script>fenced()&lt;/script>", markdown)
    @test !occursin("<img", markdown)
    @test !occursin("<script", markdown)

    for url in ("javascript:alert%281%29", "JaVaScRiPt:alert%281%29", "data:text/html,unsafe", "file:///tmp/private")
        link = JuliaForever5.webhtml(JuliaForever5.webmarkdown("[Visible label]($url)"))
        @test occursin("Visible label", link)
        @test !occursin("href=", link)
    end
    links = JuliaForever5.webhtml(JuliaForever5.webmarkdown("[HTTPS](https://example.com/path?q=1&x=2) [HTTP](http://example.com)"))
    @test occursin("https://example.com/path?q=1&amp;x=2", links)
    @test occursin("http://example.com", links)
    @test occursin("noopener noreferrer", links)
end

@testset "Julia renders the page shell and its icons" begin
    page = JuliaForever5.webpage()
    @test startswith(page, "<!doctype html>")
    @test occursin("<svg", page)
    @test occursin(r"<svg\s+viewBox=['\"]0 0 18 18['\"]", page)
    @test !occursin(raw"$(webicon", page)
    @test !occursin("&lt;svg", page)
end

@testset "Julia projects the selected child and presentation controls" begin
    snapshot = webviewfixture()
    view = JuliaForever5.webviews(snapshot)
    @test view.active == "worker"
    @test view.running
    @test !view.empty
    @test view.title == "Inspect child <workspace>"
    @test occursin("Inspect child &lt;workspace>", view.patches["messages"])
    @test !occursin("Parent-only response", view.patches["messages"])
    @test occursin("Tool activity", view.patches["messages"])
    @test occursin("Tool results", view.patches["messages"])
    @test occursin("tool-message", view.patches["messages"])
    @test occursin("Child-only &lt;pending> text", view.patches["streaming"])
    @test occursin("streaming-message", view.patches["streaming"])
    @test occursin("data-action='session'", view.patches["sessions"])
    @test occursin("worker", view.patches["sessions"])
    @test occursin("main", view.patches["sessions"])
    @test occursin("Streaming", view.patches["run-line"])
    @test occursin("18 in · 3 out · 4 cached", view.patches["run-line"])
    @test view.patches["session-count"] == "2"
    @test view.patches["component-count"] == "3"
    @test view.patches["enabled-count"] == "2 enabled"

    filtered = JuliaForever5.webviews(snapshot; sessionquery="PARENT", commandquery="cancel")
    @test occursin("Parent task", filtered.patches["sessions"])
    @test !occursin("Inspect child", filtered.patches["sessions"])
    @test filtered.active == "worker"
    @test occursin("/cancel", filtered.patches["command-list"])
    @test !occursin("/model", filtered.patches["command-list"])
    @test occursin("data-action='command'", filtered.patches["command-list"])

    empty = JuliaForever5.webviews(merge(snapshot, (; active="new", sessions=())))
    @test empty.empty
    @test !empty.running
    @test empty.patches["messages"] == ""
    @test empty.patches["streaming"] == ""
end

@testset "Julia owns dynamic catalogue discovery and filtering" begin
    snapshot = webviewfixture()
    view = JuliaForever5.webviews(snapshot)
    @test occursin("CPU inspector", view.patches["component-list"])
    @test occursin("inspector", view.patches["component-list"])
    @test occursin("data-action=\"component\"", view.patches["component-list"])
    @test occursin("data-action='filter'", view.patches["component-filters"])
    @test occursin("Required", view.patches["component-list"])

    enabled = JuliaForever5.webviews(snapshot; componentfilter="Enabled")
    @test occursin("CPU inspector", enabled.patches["component-list"])
    @test !occursin("Run workspace commands", enabled.patches["component-list"])
    disabled = JuliaForever5.webviews(snapshot; componentfilter="Disabled")
    @test occursin("Run workspace commands", disabled.patches["component-list"])
    @test !occursin("CPU inspector", disabled.patches["component-list"])
    searched = JuliaForever5.webviews(snapshot; componentquery="SAMPLES")
    @test occursin("CPU inspector", searched.patches["component-list"])
    @test !occursin("Model provider", searched.patches["component-list"])
    @test !occursin("Run workspace commands", searched.patches["component-list"])

    query = "<img src=x onerror=alert(1)>"
    missing = JuliaForever5.webviews(snapshot; componentquery=query)
    @test occursin("No components match", missing.patches["component-list"])
    @test occursin("&lt;img", missing.patches["component-list"])
    @test !occursin("<img", missing.patches["component-list"])
    @test !occursin("<script", missing.patches["component-list"])
end

@testset "Web rendering packages remain outside terminal startup" begin
    code = raw"""
        using JuliaForever5
        import HTTP
        names = Set(package.name for package in keys(Base.loaded_modules))
        @assert "HypertextLiteral" ∉ names && "Tricks" ∉ names
        replacement = (submit; host="127.0.0.1", port=0, options...) -> HTTP.serve!(request -> HTTP.Response(200, "Replacement page"), host, port)
        agent = AgentSpec(; plugins=merge(baseplugins(), (; web=replacement, journal=MemoryJournal(), logging=Returns(nothing))))
        server = serveweb(Host(agent); port=0)
        @assert String(HTTP.get("http://127.0.0.1:$(HTTP.port(server))"; proxy=nothing).body) == "Replacement page"
        @assert all(package.name ∉ ("HypertextLiteral", "Tricks") for package in keys(Base.loaded_modules))
        close(server)
        server = serveweb(Returns("Accepted"); port=0)
        @assert occursin("Julia Forever", String(HTTP.get("http://127.0.0.1:$(HTTP.port(server))"; proxy=nothing).body))
        names = Set(package.name for package in keys(Base.loaded_modules))
        @assert "HypertextLiteral" ∈ names && "Tricks" ∈ names
        close(server)
    """
    command = `$(Base.julia_cmd()) --startup-file=no --history-file=no --project=$(dirname(Base.active_project())) --threads=1,1 --color=no -e $code`
    @test success(pipeline(command; stdout=devnull))
end

@testset "The browser transports Julia views without duplicating presentation" begin
    browser = read(joinpath(@__DIR__, "..", "src", "plugins", "web", "app.js"), String)
    @test !occursin(r"\b(?:ToolRequests|ToolsCompleted|FinalResponse|UserMessage)\b", browser)
    @test !occursin(r"\b(?:renderTranscript|renderComponents|acceptSnapshot|Markdown\.parse)\s*\(", browser)
    @test !occursin(r"\bsessions\s*:\s*new\s+Map", browser)
    @test occursin("/view", browser)
    @test occursin("patches", browser)
end
