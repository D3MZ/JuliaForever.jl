struct TerminalScreen{F} <: AbstractDisplay
    publish::F
end

const TERMINAL_DISPLAY_INSTRUCTIONS = """
In this live terminal, use the provided `screen` display target and `Tachikoma` module when asked for visuals or restyling. Do not print terminal escape sequences.
- `display(screen, (; rows=6, draw))` inserts a view in the transcript; `draw(buffer, area)` renders a Tachikoma widget or anything that can draw to its buffer.
- Use `draw_frame(frame, area)` instead of `draw` for native graphics (e.g. `Tachikoma.render(image, area, frame)`). It may also accept a third argument: the visible 1-based range of the requested rows. Or pass `display(screen, pixels)` with a height-by-width matrix of `Tachikoma.ColorRGBA` for native inline images and a braille fallback.
- `display(screen, :name => (; layout, draw))` mounts or replaces a named panel. `layout(area)` returns nonoverlapping `(chat, panel)` rectangles inside the available area; use `Tachikoma.Rect()` for an empty rectangle. Pass `:name => nothing` to remove it. Panels also accept `draw_frame`.
- `display(screen, "text")` appends plain text. `:workspace => view` replaces the transcript area without hiding the composer.
- `display(screen, theme)` applies a `Tachikoma.Theme` to this session. Use `Tachikoma.ALL_THEMES` to discover the palettes.
Compute data in the tool, not in render callbacks. Draw only inside the supplied rectangle. Inline `draw` callbacks may run against an isolated buffer on a background thread after a stall; capture style and do not depend on terminal state. View changes are local and can be cleared with /reset-ui.
"""

function screentarget(screen::TerminalScreen, update, message)
    result = screen.publish(update)
    result === nothing ? message : result
end

function screendraw(spec)
    haskey(spec, :draw) != haskey(spec, :draw_frame) || throw(ArgumentError("Supply exactly one of draw or draw_frame."))
    if haskey(spec, :draw)
        (frame, area, rows) -> spec.draw(frame.buffer, area)
    else
        (frame, area, rows) -> applicable(spec.draw_frame, frame, area, rows) ? spec.draw_frame(frame, area, rows) : spec.draw_frame(frame, area)
    end
end

function Base.display(screen::TerminalScreen, spec::NamedTuple)
    rows = get(spec, :rows, 6)
    draw = screendraw(spec)
    native = haskey(spec, :draw_frame)
    rows isa Integer && rows > 0 ? screentarget(screen, anchor -> TerminalFigure(anchor, Int(rows), draw, false, InlineRepair(native)), "Queued inline view.") : (; error="Supply a positive number of rows.")
end

function Base.display(screen::TerminalScreen, (name, spec)::Pair{Symbol,<:NamedTuple})
    draw = screendraw(spec)
    panel = TerminalPanel(get(spec, :layout, area -> (Tachikoma.Rect(), area)), (frame, area) -> draw(frame, area, 1:area.height))
    screentarget(screen, Returns(name => panel), "Queued panel :$name.")
end

Base.display(screen::TerminalScreen, entry::Pair{Symbol,Nothing}) = screentarget(screen, Returns(entry), "Removed panel :$(first(entry)).")
Base.display(screen::TerminalScreen, theme::Tachikoma.Theme) = screentarget(screen, Returns(theme), "Queued theme $(theme.name).")

function Base.display(screen::TerminalScreen, text::AbstractString)
    lines = split(terminaltext(text), '\n')
    display(screen, (; rows=length(lines), draw_frame=(frame, area, visible) -> drawscreenlines!(frame.buffer, area, @view(lines[visible]))))
end

function Base.display(screen::TerminalScreen, (name, text)::Pair{Symbol,<:AbstractString})
    lines = split(terminaltext(text), '\n')
    layout = area -> begin
        height = min(length(lines), area.height ÷ 2)
        chat, panel = Tachikoma.split_layout(Tachikoma.Layout(Tachikoma.Vertical, [Tachikoma.Fill(), Tachikoma.Fixed(height)]), area)
        (chat, panel)
    end
    display(screen, name => (; layout, draw=(buffer, area) -> drawscreenlines!(buffer, area, lines)))
end

function drawscreenlines!(buffer, area, lines)
    for (i, line) in enumerate(Iterators.take(lines, area.height))
        Tachikoma.set_string!(buffer, area.x, area.y + i - 1, line, Tachikoma.tstyle(:text), area)
    end
    nothing
end

Base.display(screen::TerminalScreen, (name, value)::Pair{Symbol}) = display(screen, name => sprint(show, MIME"text/plain"(), value))
Base.display(screen::TerminalScreen, value) = display(screen, sprint(show, MIME"text/plain"(), value))

function Base.display(screen::TerminalScreen, pixels::AbstractMatrix{Tachikoma.ColorRGBA})
    isempty(pixels) && throw(ArgumentError("The pixel matrix must not be empty."))
    image = Matrix(pixels)
    map!(pixel -> iszero(pixel.a) ? Tachikoma.TRANSPARENT : pixel, image, image)
    cell = Tachikoma.cell_pixels()
    rows = clamp(cld(size(image, 1), cell.h), 1, 18)
    cache = Ref{Union{Nothing,Tuple{Tuple{Int,UnitRange{Int}},Tachikoma.PixelImage}}}(nothing)
    draw_frame = function (frame, area, visible)
        cell = Tachikoma.cell_pixels()
        width = clamp(round(Int, rows * cell.h * size(image, 2) / (cell.w * size(image, 1))), 1, area.width)
        key = (width, visible)
        if cache[] === nothing || first(cache[]) != key
            widget = Tachikoma.PixelImage(width, length(visible); bg=Tachikoma.TRANSPARENT)
            top = (first(visible) - 1) * size(image, 1) ÷ rows + 1
            bottom = cld(last(visible) * size(image, 1), rows)
            Tachikoma.load_pixels!(widget, image[top:bottom, :])
            cache[] = (key, widget)
        end
        widget = last(cache[])
        widget.style = Tachikoma.tstyle(:primary)
        Tachikoma.render(widget, Tachikoma.anchor(area, width, area.height; h=:left), frame)
    end
    display(screen, (; rows, draw_frame))
end

function withterminalscreentarget(operation, model, generation, session)
    active = Threads.Atomic{Bool}(true)
    target = TerminalScreen(make -> begin
        if active[] && model.display.open[] && model.display.generation[] == generation
            anchor = length(terminalhistory(session).lines)
            update = Base.invokelatest(make, anchor)
            trace = TOOL_TRACE[]
            if trace !== nothing
                trace(:display_queued, (; display_type=displaytype(update)))
                update = traceddisplay(trace, update)
            end
            queue!(model, Notice(session.id, :display, :terminal_display, (generation, update, trace)))
            nothing
        else
            (; error="This turn's terminal display is no longer active.")
        end
    end)
    try
        Base.ScopedValues.with(operation, SCREEN_TARGET => target)
    finally
        active[] = false
    end
end

function terminalimage(path)
    ffmpeg = Sys.which("ffmpeg")
    ffmpeg === nothing && return nothing
    header = open(io -> read(io, 24), path)
    length(header) == 24 || return nothing
    width, height = Int.(ntoh.(reinterpret(UInt32, header[17:24])))
    min(width, height) > 0 || return nothing
    scale = min(1, 480 / max(width, height))
    w, h = max(1, round(Int, scale * width)), max(1, round(Int, scale * height))
    pixels = read(pipeline(`$ffmpeg -nostdin -v error -i $path -vf scale=$w:$h -frames:v 1 -f rawvideo -pix_fmt rgba pipe:1`; stderr=devnull))
    length(pixels) == 4w * h || return nothing
    [let i = 4 * ((row - 1) * w + col - 1)
        Tachikoma.ColorRGBA(pixels[i + 1], pixels[i + 2], pixels[i + 3], pixels[i + 4])
    end for row in 1:h, col in 1:w]
end

function terminalmedia(agent, model, generation)
    images = get(agent.plugins, :image_generation, nothing)
    (images isa CodexImages && get(agent.plugins, :screen, nothing) isa Screen) || return agent
    callback = function (request)
        result = images(request)
        haskey(result, :path) || return result
        try
            pixels = terminalimage(result.path)
            if pixels !== nothing
                withterminalscreentarget(model, generation, request.session) do
                    display(Screen(), pixels)
                end
            end
        catch error
            error isa InterruptException && rethrow()
            # Rendering is optional; the PNG is still available by path.
        end
        result
    end
    AgentSpec(merge(agent.plugins, (; image_generation=callback)), agent.settings)
end

function terminalagent(agent, model, generation)
    adapter = (operation, session) -> withterminalscreentarget(operation, model, generation, session)
    screenagent(terminalmedia(agent, model, generation), adapter, TERMINAL_DISPLAY_INSTRUCTIONS; bindings=(; Tachikoma))
end

terminalcommand(callback::Base.Fix1{typeof(submit),H}, text) where {H<:Host} = parsecommand(hoststate(callback.x).agent, text)
terminalswitch(::Base.Fix1{typeof(submit),H}, session) where {H<:Host} = nothing

function terminalsubmit(callback::Base.Fix1{typeof(submit),H}, model, action, argument, draft) where {H<:Host}
    Base.invokelatest(dispatchcommand, callback.x, model.selected, action, argument)
end

function terminalsubmit(callback::Base.Fix1{typeof(submit),H}, model, action::Val{:submit}, text, draft) where {H<:Host}
    generation = model.display.generation[]
    dispatchcommand(callback.x, model.selected, action, text, agent -> terminalagent(agent, model, generation))
end
