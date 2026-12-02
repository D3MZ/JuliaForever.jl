import Tachikoma

@testset "Fast-model requests are isolated from regular inference" begin
    prompts = Channel{NamedTuple}(Inf)
    caption = "Reading the Julia project settings, checking the active environment, and comparing the installed package versions\nChecking display configuration next"
    requestlog = (request, emit) -> begin
        put!(prompts, request)
        occursin("present-tense label", request.system) ? FinalResponse(JuliaForever5.JSON.json((; label=" \0$caption \n"))) : FinalResponse("Earlier decision retained.")
    end
    plugins = merge(baseplugins(), (; provider=requestlog, journal=MemoryJournal(), logging=Returns(nothing)))
    settings = merge(defaultsettings(), (; model=Model(protocol=:chatgpt, model="regular", thinking="max", options=(regular_only=true,)),
        fast=(model="small", thinking="low"), authentication=Authentication(protocol=:none)))
    agent = AgentSpec(plugins, settings)
    call = ToolCall(:view, :julia, (code="read project",))
    @test JuliaForever5.describecall(agent, call) == caption
    label = take!(prompts)
    @test (label.model.model, label.model.thinking, label.model.protocol) == ("small", "low", :chatgpt)
    @test isempty(label.tools) && isempty(label.options) && isempty(label.model.options)
    @test length(label.history) == 1 && occursin("read project", only(label.history).content)
    @test JuliaForever5.describecall(AgentSpec(merge(plugins, (; provider=(request, emit) -> error("offline"))), settings), call) === nothing
    @test JuliaForever5.describecall(AgentSpec(plugins, merge(settings, (; fast=(model="", thinking="low")))), call) === nothing
    @test !isready(prompts)
    for invalid in ("Reading settings\n\"path\": \".\"\nI only need output requested label.",
                    "{\"label\":\"Reading settings\"} extra narration",
                    "{\"label\":\"Reading settings\",\"commentary\":\"noise\"}",
                    "{\"label\":42}", "{\"label\":\" \\n\"}")
        malformed = AgentSpec(merge(plugins, (; provider=(request, emit) -> FinalResponse(invalid))), settings)
        @test JuliaForever5.describecall(malformed, call) === nothing
    end

    latest = (UserMessage("Newest request"), ToolRequests((call,)), ToolsCompleted((ToolResult(:view, "raw output is private"),)), FinalResponse("Newest reply"))
    history = (UserMessage("Old user request"), FinalResponse("Old agent decision"), latest...)
    host = Host(agent; session=Session(:summary, history))
    compacted = fetch(submit(host, "/compact"))
    summary = take!(prompts)
    transcript = only(summary.history).content
    @test summary.model.model == "small" && isempty(summary.tools)
    @test occursin("Old user request", transcript) && occursin("Old agent decision", transcript)
    @test !occursin("Newest", transcript) && !occursin("raw output", transcript)
    @test compacted.history[1:end-1] === history
    @test contexthistory(compacted.history) == (UserMessage("Summary of earlier conversation:\nEarlier decision retained."), latest...)
    @test restore(plugins.journal(:load, :summary)).history === compacted.history
    @test fetch(submit(host, "/compact")).history === compacted.history
    @test !isready(prompts)
end

@testset "JF3-style tool cards and background labels" begin
    entered, release = Channel{Nothing}(1), Channel{Nothing}(1)
    describe = call -> (put!(entered, nothing); take!(release); "Reading settings and inspecting the current project configuration for the terminal\nChecking display configuration next")
    main = (request, emit) -> begin
        if last(request.history) isa UserMessage
            emit(StreamDelta(:reasoning, "reasoning noise"))
            emit(StreamDelta(:arguments, "argument noise"))
            ToolRequests((ToolCall(:view, :julia, (code="6 * 7",)),))
        else
            FinalResponse("The answer is 42")
        end
    end
    agent = AgentSpec(; plugins=merge(baseplugins(), (; provider=main, journal=MemoryJournal(), logging=Returns(nothing))),
        settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none))))
    host = Host(agent)
    model = TerminalModel(Base.Fix1(submit, host), activesession(host); events=host.events, describe)
    run = submit(host, "What is 6 × 7?")
    @test last(fetch(run).history).content == "The answer is 42"
    count = length(collect(run.events))
    @test timedwait(() -> Base.n_avail(model.inbox) == count, 10) === :ok
    Tachikoma.pre_render!(model)
    take!(entered)
    @test !istaskdone(only(model.activity.jobs))
    @test model.views[:main].status == "Complete"
    screen() = terminalbuffer(model; width=100, height=24)
    initial = screen()
    @test Tachikoma.find_text(initial, "The answer is 42") !== nothing
    @test Tachikoma.find_text(initial, "• julia") !== nothing
    @test Tachikoma.find_text(initial, "view = 42") === nothing
    @test Tachikoma.find_text(initial, "argument noise") === nothing
    put!(release, nothing)
    wait(only(model.activity.jobs))
    Tachikoma.pre_render!(model)
    narrow = terminalbuffer(model; width=44, height=16)
    @test Tachikoma.find_text(narrow, "❯ What is 6 × 7?") !== nothing
    @test Tachikoma.find_text(narrow, "• Reading settings") !== nothing
    @test Tachikoma.find_text(narrow, "Checking display configuration next") !== nothing
    pane = model.panes[:main]
    y = pane.last_area.y + maximum(keys(model.activity.targets)) - pane.offset - 1
    Tachikoma.update!(model, Tachikoma.MouseEvent(pane.last_area.x, y, Tachikoma.mouse_left, Tachikoma.mouse_press, false, false, false))
    details = screen()
    @test Tachikoma.find_text(details, "6 * 7") !== nothing
    @test Tachikoma.find_text(details, "view = 42") !== nothing
    Tachikoma.update!(model, Tachikoma.KeyEvent(:ctrl, 'o'))
    @test Tachikoma.find_text(screen(), "view = 42") === nothing
    @test occursin("view = 42", plainview(fetch(run)))
    styled = terminalbuffer(Session(:styled, (FinalResponse("# Heading\n\n**Important** and `Julia`"),)); width=44, height=16)
    @test Tachikoma.find_text(styled, "Important and Julia") !== nothing
    @test Tachikoma.find_text(styled, "**Important**") === nothing
    close(host.events)
end
