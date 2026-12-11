struct TerminalScreen{F} <: AbstractDisplay
    publish::F
end

function screentarget(screen, update, message)
    result = screen.publish(update)
    result === nothing || result === :queued ? message : result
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
    panel = TerminalPanel(get(spec, :layout, area -> (Rect(), area)), (frame, area) -> draw(frame, area, 1:area.height))
    screentarget(screen, Returns(name => panel), "Queued panel :$name.")
end

Base.display(screen::TerminalScreen, entry::Pair{Symbol,Nothing}) = screentarget(screen, Returns(entry), "Removed panel :$(first(entry)).")
Base.display(screen::TerminalScreen, theme::Theme) = screentarget(screen, Returns(theme), "Queued theme $(theme.name).")

function Base.display(screen::TerminalScreen, text::AbstractString)
    lines = split(sanitize(text), '\n')
    display(screen, (; rows=length(lines), draw_frame=(frame, area, visible) -> drawscreenlines!(frame.buffer, area, @view(lines[visible]))))
end

function Base.display(screen::TerminalScreen, (name, text)::Pair{Symbol,<:AbstractString})
    lines = split(sanitize(text), '\n')
    layout = area -> begin
        height = min(length(lines), area.height ÷ 2)
        chat, panel = split_layout(Layout(Vertical, [Fill(), Fixed(height)]), area)
        (chat, panel)
    end
    display(screen, name => (; layout, draw=(buffer, area) -> drawscreenlines!(buffer, area, lines)))
end

function drawscreenlines!(buffer, area, lines)
    for (i, line) in enumerate(Iterators.take(lines, area.height))
        set_string!(buffer, area.x, area.y + i - 1, line, tstyle(:text), area)
    end
    buffer
end

Base.display(screen::TerminalScreen, (name, value)::Pair{Symbol}) = display(screen, name => sprint(show, MIME"text/plain"(), value))
Base.display(screen::TerminalScreen, value) = display(screen, sprint(show, MIME"text/plain"(), value))

function Base.display(screen::TerminalScreen, pixels::AbstractMatrix{ColorRGBA})
    isempty(pixels) && throw(ArgumentError("The pixel matrix must not be empty."))
    image = Matrix(pixels)
    map!(pixel -> iszero(pixel.a) ? TRANSPARENT : pixel, image, image)
    cell = cell_pixels()
    rows = clamp(cld(size(image, 1), cell.h), 1, 18)
    cache = Ref{Union{Nothing,Tuple{Tuple{Int,UnitRange{Int}},PixelImage}}}(nothing)
    draw_frame = function (frame, area, visible)
        cell = cell_pixels()
        width = clamp(round(Int, rows * cell.h * size(image, 2) / (cell.w * size(image, 1))), 1, area.width)
        key = (width, visible)
        if cache[] === nothing || first(cache[]) != key
            widget = PixelImage(width, length(visible); bg=TRANSPARENT)
            top = (first(visible) - 1) * size(image, 1) ÷ rows + 1
            bottom = cld(last(visible) * size(image, 1), rows)
            load_pixels!(widget, image[top:bottom, :])
            cache[] = (key, widget)
        end
        widget = last(cache[])
        widget.style = tstyle(:primary)
        render(widget, anchor(area, width, area.height; h=:left), frame)
    end
    display(screen, (; rows, draw_frame))
end

function withscreen(operation, model, generation, session)
    active = Threads.Atomic{Bool}(true)
    target = TerminalScreen(make -> begin
        if active[] && model.display.open[] && model.display.generation[] == generation
            anchor = length(terminalhistory(session).lines)
            update = invokelatest(make, anchor)
            trace = TOOL_TRACE[]
            if trace !== nothing
                trace(:display_queued, (; display_type=displaytype(update)))
                update = traceddisplay(trace, update)
            end
            queue!(model, Notice(session.id, :display, :terminal_display, (generation, update, trace)))
            :queued
        else
            (; error="This turn's terminal display is no longer active.")
        end
    end)
    try
        ScopedValues.with(operation, SCREEN_TARGET => target)
    finally
        active[] = false
    end
end

function terminalimage(path)
    bytes = magickread(devnull, "$(path)[0]", "-thumbnail", "480x480>", "-depth", "8", "-format", "%w %h\n", "-write", "info:-", "rgba:-")
    if isempty(bytes)
        Matrix{ColorRGBA}(undef, 0, 0)
    else
        input = IOBuffer(bytes)
        width, height = parse.(Int, split(readline(input)))
        permutedims(reshape(reinterpret(ColorRGBA, read(input)), width, height))
    end
end

function terminalmedia(agent, model, generation)
    images = get(agent.plugins, :image_generation, nothing)
    enabled = images isa CodexImages && get(agent.plugins, :screen, nothing) isa Screen
    enabled ? terminalmedia(agent, model, generation, images) : agent
end

function terminalmedia(agent, model, generation, images)
    callback = function (request)
        result = images(request)
        if haskey(result, :path)
            try
                pixels = terminalimage(result.path)
                isempty(pixels) || withscreen(model, generation, request.session) do
                    display(Screen(), pixels)
                end
            catch error
                error isa InterruptException && rethrow()
            end
        end
        result
    end
    Agent(merge(agent.plugins, (; image_generation=callback)), agent.settings; scheduler=agent.scheduler)
end

function terminalagent(agent, model, generation)
    adapter = (operation, session) -> withscreen(operation, model, generation, session)
    screenagent(terminalmedia(agent, model, generation), adapter, :terminal_display; bindings=(; Tachikoma))
end

parsecommand(callback::HostSubmission, text) = parsecommand(hoststate(callback.x).agent, text)
terminalswitch(::HostSubmission, session) = session

submit(callback::HostSubmission, model, action, argument, draft) = invokelatest(dispatchcommand, callback.x, model.selected, action, argument)

function submit(callback::HostSubmission, model, action::Val{:submit}, text, draft)
    generation = model.display.generation[]
    dispatchcommand(callback.x, model.selected, action, text, agent -> terminalagent(agent, model, generation))
end
