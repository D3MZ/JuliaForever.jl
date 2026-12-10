using Test
using JuliaForever5
import Tachikoma

@testset "Terminal key semantics" begin
    for (key, raw, expected) in (
        ((:char, 'x'), "x", (:char, 'x')),
        ((:char, 'b'), "\eb", (:alt, 'b')),
        ((:char, 'f'), "\ef", (:alt, 'f')),
        ((:char, 'd'), "\ed", (:alt, 'd')),
        ((:backspace, '\0'), "\e\x7f", (:alt_backspace, '\0')),
        ((:enter, '\0'), "\e[13;2u", (:shift_enter, '\0')),
        ((:enter, '\0'), "\e[13;3u", (:unknown, '\0')),
        ((:enter, '\0'), "\e[13;65u", (:enter, '\0')),
        ((:enter, '\0'), "\e[27;2;13~", (:shift_enter, '\0')),
        ((:left, '\0'), "\e[1;5D", (:alt, 'b')),
        ((:right, '\0'), "\e[1;3C", (:alt, 'f')),
        ((:delete, '\0'), "\e[3;3~", (:alt_delete, '\0')),
        ((:home, '\0'), "\e[1;5H", (:ctrl_home, '\0')),
        ((:end_key, '\0'), "\e[1;5F", (:ctrl_end, '\0')),
        ((:tab, '\0'), "\e[9;2u", (:backtab, '\0')),
        ((:pageup, '\0'), "\e[5;3~", (:alt_pageup, '\0')),
        ((:pagedown, '\0'), "\e[6;3~", (:alt_pagedown, '\0')),
        ((:char, 'b'), "\e[98;3u", (:alt, 'b')),
        ((:char, 'b'), "\e[98;3;98u", (:char, 'b')),
    )
        @test JuliaForever5.terminalkey(key, raw) == expected
    end
end

@testset "Terminal editing and history" begin
    submitted = String[]
    terminal = JuliaForever5.Terminal(text -> (push!(submitted, text); text), Session(:editing))
    Tachikoma.set_text!(terminal.input, "one two")
    JuliaForever5.moveword!(terminal.input, -1)
    @test terminal.input.cursor_col == 4
    JuliaForever5.deletedraft!(terminal.input, 0)
    @test Tachikoma.text(terminal.input) == "two"
    JuliaForever5.insertdraft!(terminal.input, "α\r\nβ\t\x1b")
    @test Tachikoma.text(terminal.input) == "α\nβ    two"
    @test isempty(submitted)
    Tachikoma.set_text!(terminal.input, "   ")
    @test JuliaForever5.act!(terminal, Val(:submit), Tachikoma.KeyEvent(:enter)) === terminal
    @test isempty(submitted)
    Tachikoma.set_text!(terminal.input, "first")
    JuliaForever5.act!(terminal, Val(:submit), Tachikoma.KeyEvent(:enter))
    @test submitted == ["first"]
    @test isempty(Tachikoma.text(terminal.input))
    Tachikoma.set_text!(terminal.input, "unsent")
    JuliaForever5.act!(terminal, Val(:history), Tachikoma.KeyEvent(:up))
    @test Tachikoma.text(terminal.input) == "first"
    JuliaForever5.act!(terminal, Val(:history), Tachikoma.KeyEvent(:down))
    @test Tachikoma.text(terminal.input) == "unsent"
end

@testset "Terminal asynchronous state" begin
    terminal = JuliaForever5.Terminal(identity, Session(:voice))
    voice = JuliaForever5.TerminalVoice(:dictate, :voice)
    oldvoice = JuliaForever5.TerminalVoice(:dictate, :voice)
    terminal.voice = voice
    JuliaForever5.acceptvoice!(terminal, Notice(:voice, :voice, :terminal_voice, (oldvoice, :caption, "stale")))
    @test isempty(voice.caption)
    JuliaForever5.acceptvoice!(terminal, Notice(:voice, :voice, :terminal_voice, (voice, :listening, true)))
    @test voice.listening
    @test JuliaForever5.voicekey!(terminal, :submit)
    @test voice.stop[] && voice.send[]
    @test terminal.voice === voice
    JuliaForever5.acceptvoice!(terminal, Notice(:voice, :voice, :terminal_voice, (voice, :done, "dictated text")))
    @test terminal.voice === nothing
    @test Tachikoma.text(terminal.input) == "dictated text"
    @test !JuliaForever5.voicekey!(terminal, :submit)
    @test JuliaForever5.modelstatus(JuliaForever5.ModelsLoading()) == "Loading models…"
    @test isempty(JuliaForever5.modelids(JuliaForever5.ModelsLoading()))
end

@testset "Terminal draw boundaries" begin
    terminal = JuliaForever5.Terminal(identity, Session(:render))
    backend = JuliaForever5.terminalbuffer(terminal; width=120, height=36)
    @test occursin("render", Tachikoma.buffer_to_text(backend.buf, backend.buf.area))
    frame = Tachikoma.Frame(backend.buf, backend.buf.area, Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    @test JuliaForever5.drawtranscript!(terminal, terminal.views[:render], Tachikoma.Rect(), frame) === frame
    @test JuliaForever5.drawvoice!(JuliaForever5.TerminalVoice(:dictate, :render), backend.buf, Tachikoma.Rect()) === backend.buf
    figure = JuliaForever5.TerminalFigure(0, 1, (frame, area, rows) -> error("failed draw"), false)
    JuliaForever5.drawfigure!(figure, frame, Tachikoma.Rect(1, 1, 30, 1), 1:1)
    @test figure.failed
    @test occursin("Inline view failed", Tachikoma.buffer_to_text(backend.buf, backend.buf.area))
    terminal.display.generation[] = 1
    JuliaForever5.acceptdisplay!(terminal, Notice(:render, :display, :terminal_display, (UInt(0), figure)))
    @test isempty(terminal.display.sessions)
    JuliaForever5.acceptdisplay!(terminal, Notice(:render, :display, :terminal_display, (UInt(1), figure)))
    @test only(terminal.display.sessions[:render].figures) === figure
end

@testset "Terminal preference conversion" begin
    for (section, key, current, text, expected) in (
        (:read, :max_lines, 20, "12", 12),
        (:web, :port, 0, "65535", 65535),
        (:limits, :turns, nothing, "", Inf),
        (:tool_results, :inline_bytes, nothing, "unlimited", "unlimited"),
        (:model, :thinking, "low", "Default", "off"),
        (:codex, :enabled, "auto", "On", true),
        (:codex, :enabled, "auto", "Auto", "auto"),
    )
        preference = JuliaForever5.Preference(section, key, "", "", current)
        @test JuliaForever5.parsepreference(preference, text) == expected
    end
    port = JuliaForever5.Preference(:web, :port, "", "", 0)
    @test JuliaForever5.parsepreference(port, "65536") isa JuliaForever5.InvalidCommand
end

@testset "Codex terminal voice discovery" begin
    @test_throws JuliaForever5.CodexError JuliaForever5.codexvoicehost(nothing)
    mktempdir() do directory
        executable = joinpath(mkpath(joinpath(directory, "bin")), "codex")
        write(executable, "")
        @test JuliaForever5.codexvoicepackages(executable) == (directory, dirname(executable))
        resources = mkpath(joinpath(directory, "codex-resources", "voice"))
        helper = joinpath(mkpath(joinpath(resources, "bin")), Sys.iswindows() ? "codex-voice-host.exe" : "codex-voice-host")
        write(helper, "")
        manifest = joinpath(resources, "manifest.json")
        write(manifest, "{\"buildCommit\":\"invalid\"}")
        @test_throws JuliaForever5.CodexError JuliaForever5.codexvoicehost(executable)
        commit = repeat("a", 40)
        write(manifest, "{\"buildCommit\":\"$commit\"}")
        @test JuliaForever5.codexvoicehost(executable) == (; helper, commit)
        packaged = joinpath(mkpath(joinpath(directory, "CodexCLI.app", "Contents", "MacOS")), "codex")
        write(packaged, "")
        @test JuliaForever5.codexvoicepackages(packaged) == (directory,)
    end
    environment = JuliaForever5.codexvoiceenv(Dict("HOME"=>"/audio", "OPENAI_API_KEY"=>"excluded", "PULSE_SERVER"=>"local", "GST_PLUGIN_PATH"=>"untrusted"))
    @test environment["HOME"] == "/audio"
    @test environment["PULSE_SERVER"] == "local"
    @test isempty(environment["GST_PLUGIN_PATH"])
    @test !haskey(environment, "OPENAI_API_KEY")
end

@testset "Filtered terminal picker rendering" begin
    terminal = JuliaForever5.Terminal(identity, Session(:settings))
    menu = JuliaForever5.SettingsPicker(defaultsettings())
    terminal.picker = menu
    for character in "model"
        JuliaForever5.dispatchkey!(terminal, menu, Tachikoma.KeyEvent(:char, character))
    end
    @test Tachikoma.text(menu.search) == "model"
    @test !isempty(menu.visible)
    @test all(index -> JuliaForever5.matches(menu.rows[index], ["model"]), menu.visible)
    for (width, height) in ((120, 36), (36, 10), (12, 4))
        backend = JuliaForever5.terminalbuffer(terminal; width, height)
        @test backend.buf.area == Tachikoma.Rect(1, 1, width, height)
    end
    JuliaForever5.dispatchkey!(terminal, menu, Tachikoma.KeyEvent(:escape))
    @test terminal.picker === nothing
    terminal.picker = JuliaForever5.commandpicker("/v")
    backend = JuliaForever5.terminalbuffer(terminal; width=120, height=36)
    @test occursin("Commands", Tachikoma.buffer_to_text(backend.buf, backend.buf.area))
end

@testset "Procedural terminal intro" begin
    model = JuliaForever5.Terminal(identity, Session(:intro))
    settings = JuliaForever5.IntroSettings()
    intro = JuliaForever5.Intro(() -> model, settings)
    backend = Tachikoma.TestBackend(120, 36)
    frame = Tachikoma.Frame(backend.buf, backend.buf.area, Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    intro.motion = true
    Tachikoma.view(intro, frame)
    entering = copy(backend.buf.content)
    intro.tick = settings.hit_frames
    Tachikoma.view(intro, frame)
    impact = copy(backend.buf.content)
    intro.tick = JuliaForever5.settled(settings)
    Tachikoma.view(intro, frame)
    resting = copy(backend.buf.content)
    @test entering != impact != resting
    @test length(unique(cell.style.fg for cell in resting)) > 5
    intro.motion = false
    intro.tick = 0
    Tachikoma.view(intro, frame)
    @test backend.buf.content == resting
    Tachikoma.view(intro, frame)
    @test backend.buf.content == resting

    for area in (Tachikoma.Rect(5, 5, 0, 0), Tachikoma.Rect(5, 5, 20, 0), Tachikoma.Rect(5, 5, 1, 1), Tachikoma.Rect(5, 5, 20, 4), Tachikoma.Rect(5, 5, 100, 20))
        Tachikoma.reset!(backend.buf)
        original = copy(backend.buf.content)
        viewport = Tachikoma.Frame(backend.buf, area, Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
        JuliaForever5.blit!(viewport, intro.art)
        JuliaForever5.overlay!(viewport, intro.prompt)
        JuliaForever5.flash!(viewport, 0, 6)
        outside = [Tachikoma.buf_index(backend.buf, x, y) for x in 1:120, y in 1:36 if !contains(area, x, y)]
        @test backend.buf.content[outside] == original[outside]
    end

    intro.loading = @async model
    wait(intro.loading)
    intro.phase = JuliaForever5.IntroReady(intro.tick)
    intro.tick += 1
    model.terminal = Tachikoma.Terminal(; io=IOBuffer(), size=(rows=36, cols=120), external_size=true)
    Tachikoma.update!(intro, Tachikoma.KeyEvent('x'))
    @test intro.phase isa JuliaForever5.IntroStarted
    @test isempty(Tachikoma.text(model.input))
    Tachikoma.update!(intro, Tachikoma.KeyEvent('x', Tachikoma.key_repeat))
    @test isempty(Tachikoma.text(model.input))
    Tachikoma.update!(intro, Tachikoma.KeyEvent('x', Tachikoma.key_release))
    Tachikoma.update!(intro, Tachikoma.KeyEvent('y'))
    @test Tachikoma.text(model.input) == "y"
end
