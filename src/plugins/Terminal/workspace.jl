struct TerminalScreen{F} <: AbstractDisplay
    publish::F
end

function screentarget(screen, update, message)
    result = screen.publish(update)
    result === nothing || result === :queued ? message : result
end

function screendraw(spec)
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
    screentarget(screen, anchor -> TerminalFigure(anchor, Int(rows), draw, InlineRepair(native)), "Queued inline view.")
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

function drawscreenlines!(buffer, area, lines, style=tstyle(:text))
    for (i, line) in enumerate(Iterators.take(lines, area.height))
        set_string!(buffer, area.x, area.y + i - 1, line, style, area)
    end
    buffer
end

Base.display(screen::TerminalScreen, (name, value)::Pair{Symbol}) = display(screen, name => sprint(show, MIME"text/plain"(), value))
Base.display(screen::TerminalScreen, value) = display(screen, sprint(show, MIME"text/plain"(), value))

function Base.display(screen::TerminalScreen, pixels::AbstractMatrix{ColorRGBA})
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
            anchor = length(transcript(session).lines)
            update = invokelatest(make, anchor)
            trace = TOOL_TRACE[]
            if trace !== nothing
                trace(:display_queued, (; display_type=displaytype(update)))
                update = traceddisplay(trace, update)
            end
            queue!(model, Notice(session.id, :display, :terminal_display, (generation, update, trace)))
            :queued
        else
            :detached
        end
    end)
    try
        ScopedValues.with(operation, SCREEN_TARGET => target)
    finally
        active[] = false
    end
end

function update!(model::Terminal, event::TaskEvent{VisualThumbnail})
    model.transcript.thumbnails[event.value.id] = event.value
    empty!(model.transcript)
    model
end

function terminalagent(agent, model, generation)
    adapter = (operation, session) -> withscreen(operation, model, generation, session)
    screenagent(agent, adapter, :terminal_display; bindings=(; Tachikoma))
end

parsecommand(callback::HostSubmission, text) = parsecommand(hoststate(callback.x).agent, text)
terminalswitch(::HostSubmission, session) = session

drain(::Nothing) = nothing
drain(task::Task) = wait(task)

function submit(callback::HostSubmission, model, action, argument, draft)
    drain(model.submission)
    submit(callback.x, model.selected, action, argument)
end

function send!(model, callback::HostSubmission, ::Val{:submit}, text, _)
    author = writer(model)
    passage = excerpt(author)
    turns = messageids(hoststate(callback.x).sessions[model.selected])
    message = ChatMessage(UserMessage(prompt(passage, turns, author.page)))
    anchor = stage!(author, passage.stop)
    publish!(model)
    chat, generation = model.selected, model.display.generation[]
    previous = model.submission
    model.submission = Threads.@spawn begin
        drain(previous)
        invokelatest(submit!, model, callback.x, chat, message, generation, anchor)
    end
    model
end

submitted(handle::RunHandle) = handle
submitted(reply::ThreadReply) = reply.input

function submit!(model::Terminal, host, chat, message, generation, anchor)
    adapt = agent -> terminalagent(agent, model, generation)
    handle = submitted(dispatchprompt(host, chat, message, adapt, "terminal"))
    client = model.client
    anchor!(client.notebook, client.journal, string(chat), client.id, anchor, handle.id)
    attach!(model, handle, model.events)
end
