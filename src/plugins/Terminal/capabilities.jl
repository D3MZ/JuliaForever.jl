function terminalapp(model; io=nothing, input=nothing, tty_out=nothing, tty_size=nothing, on_terminal=nothing,
                     fps=DEFAULTS.terminal.fps, on_incident=repairsink(model), options...)
    watch!(performance(model), fps, on_incident)
    if Sys.isunix() && io === nothing && input === nothing && tty_out === nothing && stdin isa Base.TTY
        open("/dev/tty", "w") do output
            terminalapp(model, output; on_terminal, fps, options...)
        end
    else
        Tachikoma.app(model; default_bindings=false, io, input, tty_out, tty_size, on_terminal, fps, options...)
    end
end

function terminalapp(model, io; on_terminal, on_stdout=nothing, on_stderr=nothing, options...)
    # The injected driver leaves raw mode and sizing to us and skips the
    # blocking handshake. Its draw and input loops stay unchanged.
    input = Base.TTY(Base.Libc.dup(RawFD(0)))
    previous = Tachikoma.INPUT_IO[]
    model.reports = Set{Symbol}()
    Tachikoma.set_raw_mode!(true)
    try
        Tachikoma.app(model; default_bindings=false, io, input, tty_size=Tachikoma.terminal_size(), on_terminal,
            on_stdout=something(on_stdout, Returns(nothing)), on_stderr=something(on_stderr, Returns(nothing)), options...)
    finally
        model.reports = nothing
        Tachikoma.set_raw_mode!(false)
        Tachikoma.INPUT_IO[] = previous
        close(input)
        restoreinput!(model)
    end
end

resizeterminal!(::Nothing, terminal) = nothing
function resizeterminal!(pending, terminal)
    Tachikoma.set_size!(terminal, Tachikoma.terminal_size())
    nothing
end

const TERMINAL_REPORTS = (
    (:cells, "\e[16t", r"\A\e\[6;(\d+);(\d+)t\z"),
    (:text, "\e[14t", r"\A\e\[4;(\d+);(\d+)t\z"),
    (:sixel, "\e[?2;1;0S", r"\A\e\[\?2;(\d+)(?:;(\d+);(\d+))?S\z"),
    (:keyboard, Tachikoma.KITTY_KEYBOARD_QUERY, r"\A\e\[\?\d*u\z"),
    (:kitty, "\e_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\e\\", r"\A\e_Gi=31;([^\e]*)\e\\\z"),
)

probe!(::Nothing, terminal) = nothing
function probe!(pending, terminal)
    Tachikoma._load_sixel_scale!()
    pixels = Tachikoma._detect_cell_pixels_prefs!() || Tachikoma._detect_cell_pixels_ioctl!()
    graphics = terminal.graphics_protocol
    auto = graphics == Tachikoma.gfx_none && lowercase(get(ENV, "TACHIKOMA_GFX", "")) != "none"
    pixels || push!(pending, :cells, :text)
    (auto || graphics == Tachikoma.gfx_sixel) && push!(pending, :sixel)
    auto && push!(pending, :kitty)
    push!(pending, :keyboard)
    for (name, query, _) in TERMINAL_REPORTS
        name in pending && print(terminal.io, query)
    end
    flush(terminal.io)
    # Some older terminals display unsupported Kitty queries as text.
    auto && (terminal.pending_clear = true)
    nothing
end

function Tachikoma.post_render!(model::Terminal)
    monitor = model.performance
    !iszero(monitor.budget) && observe!(monitor)
    model.reports !== nothing && model.terminal.frame_count == 1 && probe!(model.reports, model.terminal)
    startweb!(model.web, model)
    monitor.finish = time_ns()
    nothing
end

acceptreport!(::Nothing, terminal, raw) = false
function acceptreport!(pending, terminal, raw)
    if !isempty(pending) && !isempty(raw) && first(raw) == 0x1b
        response = String(copy(raw))
        for (name, _, pattern) in TERMINAL_REPORTS
            name in pending || continue
            reply = match(pattern, response)
            reply === nothing && continue
            delete!(pending, name)
            acceptreport!(terminal, pending, Val(name), reply.captures)
            return true
        end
    end
    false
end

function acceptreport!(terminal, pending, ::Val{:cells}, (height, width))
    Tachikoma._set_cell_pixel_direct!(parse(Int, width), parse(Int, height)) && delete!(pending, :text)
    nothing
end

function acceptreport!(terminal, pending, ::Val{:text}, (height, width))
    Tachikoma._set_cell_pixel_info!(parse(Int, width), parse(Int, height), terminal.size.width, terminal.size.height)
    nothing
end

function acceptreport!(terminal, pending, ::Val{:keyboard}, fields)
    print(terminal.io, Tachikoma.KITTY_KEYBOARD_ON)
    terminal.kitty_keyboard = true
    flush(terminal.io)
    nothing
end

function acceptreport!(terminal, pending, ::Val{:sixel}, (status, width, height))
    if status == "0" && width !== nothing && height !== nothing
        w, h = parse(Int, width), parse(Int, height)
        if min(w, h) > 0
            Tachikoma.SIXEL_AREA_PX[] = (; w, h)
            terminal.graphics_protocol == Tachikoma.gfx_none && graphics!(terminal, Tachikoma.gfx_sixel)
        end
    end
    nothing
end

function acceptreport!(terminal, pending, ::Val{:kitty}, (status,))
    status == "OK" && graphics!(terminal, Tachikoma.gfx_kitty)
    nothing
end

function graphics!(terminal, protocol)
    terminal.graphics_protocol = protocol
    Tachikoma.GRAPHICS_PROTOCOL[] = protocol
    nothing
end
