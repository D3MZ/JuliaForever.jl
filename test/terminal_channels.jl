using Test, JuliaForever5, Tachikoma

@testset "Terminal inbox preserves concurrent updates and wakeups" begin
    model = TerminalModel(Returns(nothing), Session(:main))
    wakes = Channel{Nothing}(Inf)
    Tachikoma.set_wake!(model, () -> put!(wakes, nothing))
    writers = [Threads.@spawn JuliaForever5.queue!(model, Notice(:main, :stream, :delta, StreamDelta(:text, "$index,"))) for index in 1:80]
    foreach(fetch, writers)
    @test Tachikoma.has_pending_output(model)
    Tachikoma.pre_render!(model)
    @test count(==(','), model.views[:main].streaming) == 64
    @test Tachikoma.has_pending_output(model)
    Tachikoma.pre_render!(model)
    @test !Tachikoma.has_pending_output(model)
    @test Set(parse.(Int, split(model.views[:main].streaming, ','; keepempty=false))) == Set(1:80)
    close(wakes)
    @test length(collect(wakes)) == 80
    close(model.wake)
    close(model.display.open)
end

@testset "Display reset rejects stale queued updates" begin
    model = TerminalModel(Returns(nothing), Session(:main))
    traces = Channel{Symbol}(Inf)
    trace = (kind, fields) -> put!(traces, kind)
    figure = JuliaForever5.TerminalFigure(0, 1, Returns(nothing), false)
    JuliaForever5.queue!(model, Notice(:main, :display, :terminal_display, (model.display.generation, figure, trace)))
    JuliaForever5.resetdisplay!(model)
    Tachikoma.pre_render!(model)
    @test take!(traces) == :display_dropped
    @test isempty(model.display.sessions)
    JuliaForever5.queue!(model, Notice(:main, :display, :terminal_display, (model.display.generation, figure, trace)))
    Tachikoma.pre_render!(model)
    @test take!(traces) == :display_applied
    @test length(model.display.sessions[:main].figures) == 1
    target = JuliaForever5.withterminalscreentarget(model, model.display.generation, Session(:main)) do
        JuliaForever5.SCREEN_TARGET[]
    end
    @test occursin("no longer active", display(target, "late display").error)
    close(model.wake)
    close(model.display.open)
end

@testset "Voice stop channels retain send and cancellation decisions" begin
    model = TerminalModel(Returns(nothing), Session(:main))
    voice = model.voice = JuliaForever5.TerminalVoice(:dictate, :main)
    voice.listening = true
    @test !JuliaForever5.voicesend(voice)
    JuliaForever5.stopvoice!(model; send=true)
    @test JuliaForever5.voicesend(voice)
    @test model.voice === voice
    @test !isopen(voice.stop)
    JuliaForever5.stopvoice!(model; send=true)
    @test JuliaForever5.voicesend(voice)
    cancelled = model.voice = JuliaForever5.TerminalVoice(:voice, :main)
    JuliaForever5.stopvoice!(model)
    @test model.voice === nothing
    @test !JuliaForever5.voicesend(cancelled)
    JuliaForever5.acceptvoice!(model, Notice(:main, :voice, :terminal_voice, (cancelled, :caption, "late")))
    @test model.voice === nothing
    close(model.wake)
    close(model.display.open)
end

@testset "Actual terminal app processes streamed notices and keyboard exit" begin
    input, output = Base.BufferStream(), IOBuffer()
    events, ready, applied, commands = Channel{Notice}(Inf), Channel{Nothing}(1), Channel{String}(1), Channel{String}(4)
    callback = text -> (put!(commands, text); Val(:quit))
    model = TerminalModel(callback, Session(:main, (UserMessage("Show the streamed response."),)); events)
    application = Threads.@spawn JuliaForever5.terminalapp(model; io=output, input, tty_size=(rows=32, cols=110), fps=60,
        on_terminal=terminal -> put!(ready, nothing))
    @test timedwait(() -> isready(ready) || istaskdone(application), 20) == :ok
    istaskdone(application) && fetch(application)
    take!(ready)
    for word in ("Channel ", "ownership ", "keeps ", "the ", "terminal ", "responsive.")
        put!(events, Notice(:main, :stream, :delta, StreamDelta(:text, word)))
    end
    trace = (kind, fields) -> kind === :display_applied && put!(applied, model.views[:main].streaming)
    figure = JuliaForever5.TerminalFigure(0, 1, Returns(nothing), false)
    put!(events, Notice(:main, :display, :terminal_display, (UInt(0), figure, trace)))
    try
        @test timedwait(() -> isready(applied) || istaskdone(application), 20) == :ok
        @test isready(applied)
        isready(applied) && @test take!(applied) == "Channel ownership keeps the terminal responsive."
    finally
        close(events)
        write(input, '\x04')
        flush(input)
    end
    @test timedwait(() -> istaskdone(application), 10) == :ok
    wait(application)
    close(input)
    @test model.quit
    @test !isopen(model.display.open)
    @test take!(commands) == "/quit"
    @test occursin("Channel", String(take!(output)))
    close(model.wake)
end
