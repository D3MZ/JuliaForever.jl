import Tachikoma

@testset "Live Julia display scopes native terminal views" begin
    descriptions = Channel{String}(Inf)
    logpath, logstream = mktemp()
    close(logstream)
    source(prompt) = if prompt == "seed"
        "answer = 42"
    elseif prompt == "draw"
        """
        import Tachikoma
        display(screen, (; rows=2, draw=(buffer, area) -> Tachikoma.set_string!(buffer, area.x, area.y, "Inline: \$answer")))
        display(screen, fill(Tachikoma.ColorRGBA(255, 40, 150), 32, 18))
        display(screen, :side => (; layout=area -> (
            Tachikoma.Rect(area.x, area.y, area.width - 16, area.height),
            Tachikoma.Rect(area.x + area.width - 16, area.y, 16, area.height)),
            draw=(buffer, area) -> Tachikoma.set_string!(buffer, area.x, area.y, "LIVE PANEL")))
        display(screen, Tachikoma.ALL_THEMES[2])
        """
    elseif prompt == "break panel"
        """
        display(screen, :broken => (; layout=area -> (area, area), draw=(args...) -> nothing))
        """
    elseif prompt == "break inline"
        """
        display(screen, (; rows=1, draw=(args...) -> error("deliberate")))
        """
    else
        "answer"
    end
    inference = (request, emit) -> begin
        event = last(request.history)
        if event isa UserMessage
            put!(descriptions, only(tool.description for tool in request.tools if tool.name === :julia))
            return ToolRequests((ToolCall(:art, :julia, (code=source(event.content),)),))
        end
        FinalResponse("Complete")
    end
    agent = AgentSpec(; plugins=merge(baseplugins(), (; provider=inference, journal=MemoryJournal(), logging=JF.RunLog(logpath))),
        settings=merge(defaultsettings(), (; authentication=Authentication(protocol=:none))))
    host = Host(agent)
    fetch(submit(host, "seed"))
    @test !occursin("`screen`", take!(descriptions)) # CLI / SDK runs do not advertise a live terminal.

    model = TerminalModel(Base.Fix1(submit, host), activesession(host))
    enter(text) = begin
        Tachikoma.set_text!(model.input, text)
        Tachikoma.update!(model, Tachikoma.KeyEvent(:enter))
    end
    # Wake receipts are deterministic even when the forwarding task has not
    # caught up with a completed run; a finished notice is the last in FIFO.
    wakes = Channel{Nothing}(Inf)
    Tachikoma.set_wake!(model, () -> put!(wakes, nothing))
    function runturndisplay(text, displays)
        enter(text)
        handle = hoststate(host).runs[model.selected]
        result = fetch(handle)
        @test occursin("`screen`", take!(descriptions))
        records = count(notice -> notice.run === handle.id, (take!(host.events) for _ in Iterators.takewhile(isready, Iterators.repeated(host.events))))
        @test timedwait(() -> Base.n_avail(wakes) >= records + displays, 10) === :ok
        Base.n_avail(wakes) >= records + displays || error("Missing terminal wake; tool returned $(last(result.history).content)")
        for _ in 1:(records + displays)
            take!(wakes)
        end
        Tachikoma.pre_render!(model)
        result
    end

    result = runturndisplay("draw", 4)
    @test last(filter(event -> event isa ToolsCompleted, result.history)).results[1].value == "\"Queued theme $(Tachikoma.ALL_THEMES[2].name).\""
    original_theme = Tachikoma.theme()
    backend = terminalbuffer(model; width=100, height=40)
    @test Tachikoma.theme() === original_theme
    @test Tachikoma.find_text(backend, "Inline: 42") !== nothing
    @test Tachikoma.find_text(backend, "LIVE PANEL") !== nothing
    @test Tachikoma.find_text(backend, "Complete") !== nothing
    @test Tachikoma.find_text(backend, "⣿") !== nothing

    protocol = Tachikoma.GRAPHICS_PROTOCOL[]
    try
        Tachikoma.GRAPHICS_PROTOCOL[] = Tachikoma.gfx_kitty
        frame = Tachikoma.Frame(Tachikoma.Buffer(Tachikoma.Rect(1, 1, 100, 40)), Tachikoma.Rect(1, 1, 100, 40), Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
        Tachikoma.view(model, frame)
        @test only(frame.gfx_regions).format === Tachikoma.gfx_fmt_kitty
        Tachikoma.handle_key!(model.panes[:main], Tachikoma.KeyEvent(:home))
        tiny = Tachikoma.Rect(1, 1, 100, 10)
        frame = Tachikoma.Frame(Tachikoma.Buffer(tiny), tiny, Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
        Tachikoma.view(model, frame)
        @test isempty(frame.gfx_regions)
    finally
        Tachikoma.GRAPHICS_PROTOCOL[] = protocol
    end

    runturndisplay("break panel", 1)
    recovered = terminalbuffer(model; width=100, height=40)
    @test Tachikoma.find_text(recovered, "Julia Forever") !== nothing
    @test !any(entry -> first(entry) === :broken, model.display.sessions[:main].panels)
    runturndisplay("break inline", 1)
    Tachikoma.handle_key!(model.panes[:main], Tachikoma.KeyEvent(:end_key))
    @test Tachikoma.find_text(terminalbuffer(model; width=100, height=40), "[Inline view failed]") !== nothing

    enter("/new other")
    plain = terminalbuffer(model; width=100, height=40)
    @test Tachikoma.find_text(plain, "LIVE PANEL") === nothing
    @test Tachikoma.find_text(plain, "Inline: 42") === nothing
    enter("/switch main")
    @test Tachikoma.find_text(terminalbuffer(model; width=100, height=40), "LIVE PANEL") !== nothing
    generation = model.display.generation[]
    @test "/reset-ui" in commandcompletions("/reset-")
    enter("/reset-ui")
    put!(model.inbox, Notice(:main, :display, :terminal_display, (generation, Tachikoma.ALL_THEMES[2])))
    Tachikoma.pre_render!(model)
    @test !haskey(model.display.sessions, :main)
    @test isempty(model.input.lines[1])
    restored = terminalbuffer(model; width=100, height=40)
    @test Tachikoma.find_text(restored, "LIVE PANEL") === nothing
    @test Tachikoma.find_text(restored, "Inline: 42") === nothing
    events = map(JF.jsoninput, readlines(logpath))
    @test any(event -> event.event == "display_drawn" && event.display_type == "inline" && event.call_id == "art", events)
    @test any(event -> event.event == "display_failed" && event.display_type == "inline" && event.error_type == "ErrorException", events)
    rm(logpath)
    close(host.events)
end
