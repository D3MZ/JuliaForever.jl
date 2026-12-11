function terminalapp(model; io=nothing, input=nothing, tty_out=nothing, tty_size=nothing, on_terminal=nothing,
                     fps=DEFAULTS.terminal.fps, on_incident=repairsink(model), options...)
    monitor = performance(model)
    watch!(monitor, fps, on_incident)
    try
        if Sys.isunix() && io === nothing && input === nothing && tty_out === nothing && stdin isa Base.TTY
            open("/dev/tty", "w") do output
                terminalapp(model, output; on_terminal, fps, options...)
            end
        else
            app(model; default_bindings=false, io, input, tty_out, tty_size, on_terminal, fps, options...)
        end
    catch error
        report!(incidents(monitor), :terminal, :app, error, catch_backtrace())
        rethrow()
    end
end

function terminalapp(model, io; on_terminal, on_stdout=nothing, on_stderr=nothing, options...)

    input = Base.TTY(Base.Libc.dup(RawFD(0)))
    previous = INPUT_IO[]
    model.reports = Set{Symbol}()
    set_raw_mode!(true)
    try
        app(model; default_bindings=false, io, input, tty_size=terminal_size(), on_terminal,
            on_stdout=something(on_stdout, identity), on_stderr=something(on_stderr, identity), options...)
    finally
        model.reports = nothing
        set_raw_mode!(false)
        INPUT_IO[] = previous
        close(input)
        restoreinput!(model)
    end
end

resizeterminal!(::Nothing, terminal) = terminal
function resizeterminal!(pending, terminal)
    set_size!(terminal, terminal_size())
    terminal
end

const TERMINAL_REPORTS = (
    (:cells, "\e[16t", r"\A\e\[6;(\d+);(\d+)t\z"),
    (:text, "\e[14t", r"\A\e\[4;(\d+);(\d+)t\z"),
    (:sixel, "\e[?2;1;0S", r"\A\e\[\?2;(\d+)(?:;(\d+);(\d+))?S\z"),
    (:keyboard, KITTY_KEYBOARD_QUERY, r"\A\e\[\?\d*u\z"),
    (:kitty, "\e_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\e\\", r"\A\e_Gi=31;([^\e]*)\e\\\z"),
)

probe!(::Nothing, terminal) = terminal
function probe!(pending, terminal)
    Tachikoma._load_sixel_scale!()
    pixels = Tachikoma._detect_cell_pixels_prefs!() || Tachikoma._detect_cell_pixels_ioctl!()
    graphics = terminal.graphics_protocol
    auto = graphics == gfx_none && lowercase(get(ENV, "TACHIKOMA_GFX", "")) != "none"
    pixels || push!(pending, :cells, :text)
    (auto || graphics == gfx_sixel) && push!(pending, :sixel)
    auto && push!(pending, :kitty)
    push!(pending, :keyboard)
    for (name, query, _) in TERMINAL_REPORTS
        name in pending && print(terminal.io, query)
    end
    flush(terminal.io)
    # Older terminals may display unsupported Kitty queries as text.
    auto && (terminal.pending_clear = true)
    terminal
end

function post_render!(model::Terminal)
    monitor = model.performance
    !iszero(monitor.budget) && observe!(monitor)
    model.reports !== nothing && model.terminal.frame_count == 1 && probe!(model.reports, model.terminal)
    startweb!(model.web, model)
    monitor.finish = time_ns()
    model
end

acceptreport!(::Nothing, terminal, raw) = false
function acceptreport!(pending, terminal, raw)
    if !isempty(pending) && !isempty(raw) && first(raw) == 0x1b
        response = String(copy(raw))
        any(TERMINAL_REPORTS) do (name, _, pattern)
            reply = name in pending ? match(pattern, response) : nothing
            if reply !== nothing
                delete!(pending, name)
                acceptreport!(terminal, pending, Val(name), reply.captures)
            end
            reply !== nothing
        end
    else
        false
    end
end

function acceptreport!(terminal, pending, ::Val{:cells}, (height, width))
    Tachikoma._set_cell_pixel_direct!(parse(Int, width), parse(Int, height)) && delete!(pending, :text)
    terminal
end

function acceptreport!(terminal, pending, ::Val{:text}, (height, width))
    Tachikoma._set_cell_pixel_info!(parse(Int, width), parse(Int, height), terminal.size.width, terminal.size.height)
    terminal
end

function acceptreport!(terminal, pending, ::Val{:keyboard}, fields)
    print(terminal.io, KITTY_KEYBOARD_ON)
    terminal.kitty_keyboard = true
    flush(terminal.io)
    terminal
end

function acceptreport!(terminal, pending, ::Val{:sixel}, (status, width, height))
    if status == "0" && width !== nothing && height !== nothing
        w, h = parse(Int, width), parse(Int, height)
        if min(w, h) > 0
            SIXEL_AREA_PX[] = (; w, h)
            terminal.graphics_protocol == gfx_none && graphics!(terminal, gfx_sixel)
        end
    end
    terminal
end

function acceptreport!(terminal, pending, ::Val{:kitty}, (status,))
    status == "OK" && graphics!(terminal, gfx_kitty)
    terminal
end

function graphics!(terminal, protocol)
    terminal.graphics_protocol = protocol
    GRAPHICS_PROTOCOL[] = protocol
    terminal
end
