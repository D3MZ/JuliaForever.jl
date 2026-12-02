struct TerminalScreen <: AbstractDisplay end
const SCREEN_TARGET = Base.ScopedValues.ScopedValue{Union{Nothing,Function}}(nothing)

const TERMINAL_DISPLAY_INSTRUCTIONS = """
In this live terminal, use the provided `screen` display target and `Tachikoma` module when asked for visuals or restyling. Do not print terminal escape sequences.
- `display(screen, (; rows=6, draw))` inserts a view in the transcript; `draw(buffer, area)` renders a Tachikoma widget or anything that can draw to its buffer.
- Use `draw_frame(frame, area)` instead of `draw` for native graphics (e.g. `Tachikoma.render(image, area, frame)`). It may also accept a third argument: the visible 1-based range of the requested rows. Or pass `display(screen, pixels)` with a height-by-width matrix of `Tachikoma.ColorRGBA` for native inline images and a braille fallback.
- `display(screen, :name => (; layout, draw))` mounts or replaces a named panel. `layout(area)` returns nonoverlapping `(chat, panel)` rectangles inside the available area; use `Tachikoma.Rect()` for an empty rectangle. Pass `:name => nothing` to remove it. Panels also accept `draw_frame`.
- `display(screen, theme)` applies a `Tachikoma.Theme` to this session. Use `Tachikoma.ALL_THEMES` to discover the palettes.
Compute data in the tool, not in render callbacks. Draw only inside the supplied rectangle. View changes are local to this running terminal and can be cleared with /reset-ui.
"""

function screentarget(update, message)
    target = SCREEN_TARGET[]
    target === nothing && throw(ArgumentError("The screen is only available during a Julia tool call from the live terminal."))
    target(update)
    message
end

function screendraw(spec)
    haskey(spec, :draw) != haskey(spec, :draw_frame) || throw(ArgumentError("Supply exactly one of draw or draw_frame."))
    if haskey(spec, :draw)
        (frame, area, rows) -> spec.draw(frame.buffer, area)
    else
        (frame, area, rows) -> applicable(spec.draw_frame, frame, area, rows) ? spec.draw_frame(frame, area, rows) : spec.draw_frame(frame, area)
    end
end

function Base.display(::TerminalScreen, spec::NamedTuple)
    rows = get(spec, :rows, 6)
    rows isa Integer && !(rows isa Bool) && 1 <= rows <= 200 || throw(ArgumentError("Inline views need 1–200 rows."))
    draw = screendraw(spec)
    screentarget(anchor -> TerminalFigure(anchor, Int(rows), draw, false), "Queued inline view.")
end

function Base.display(::TerminalScreen, (name, spec)::Pair{Symbol,<:NamedTuple})
    draw = screendraw(spec)
    panel = TerminalPanel(spec.layout, (frame, area) -> draw(frame, area, 1:area.height))
    screentarget(Returns(name => panel), "Queued panel :$name.")
end

Base.display(::TerminalScreen, entry::Pair{Symbol,Nothing}) = screentarget(Returns(entry), "Removed panel :$(first(entry)).")
Base.display(::TerminalScreen, theme::Tachikoma.Theme) = screentarget(Returns(theme), "Queued theme $(theme.name).")

function Base.display(screen::TerminalScreen, pixels::AbstractMatrix{Tachikoma.ColorRGBA})
    isempty(pixels) && throw(ArgumentError("The pixel matrix must not be empty."))
    image = Matrix(pixels)
    cell = Tachikoma.cell_pixels()
    rows = clamp(cld(size(image, 1), cell.h), 1, 18)
    cache = Ref{Union{Nothing,Tuple{Tuple{Int,UnitRange{Int}},Tachikoma.PixelImage}}}(nothing)
    draw_frame = function (frame, area, visible)
        cell = Tachikoma.cell_pixels()
        width = clamp(round(Int, rows * cell.h * size(image, 2) / (cell.w * size(image, 1))), 1, area.width)
        key = (width, visible)
        if cache[] === nothing || first(cache[]) != key
            widget = Tachikoma.PixelImage(width, length(visible))
            top = (first(visible) - 1) * size(image, 1) ÷ rows + 1
            bottom = cld(last(visible) * size(image, 1), rows)
            Tachikoma.load_pixels!(widget, image[top:bottom, :])
            cache[] = (key, widget)
        end
        Tachikoma.render(last(cache[]), Tachikoma.Rect(area.x, area.y, width, area.height), frame)
    end
    display(screen, (; rows, draw_frame))
end

function terminalagent(agent, model, generation)
    code = get(agent.plugins, :code, nothing)
    tool = get(agent.settings.tools, :julia, nothing)
    (tool === nothing || !(code isa CodeMode)) && return agent
    description = tool.description * " Use `screen` and Tachikoma to render inline graphics, panels, and themes in the live terminal."
    julia = ToolSpec(tool.name, description, tool.parameters, tool.plan)
    tools = merge(agent.settings.tools, (; julia))
    system = agent.settings.system * "\n\n" * TERMINAL_DISPLAY_INSTRUCTIONS
    callback = function (request)
        active = Threads.Atomic{Bool}(true)
        target = make -> begin
            active[] && model.display.open[] && model.display.generation[] == generation ||
                throw(ArgumentError("The terminal view is no longer available to this call; start a new turn to change it."))
            session = request.session
            anchor = length(terminalhistory(session.history).lines)
            update = Base.invokelatest(make, anchor)
            trace = TOOL_TRACE[]
            if trace !== nothing
                trace(:display_queued, (; display_type=displaytype(update)))
                update = traceddisplay(trace, update)
            end
            queue!(model, Notice(session.id, :display, :terminal_display, (generation, update, trace)))
        end
        try
            Base.ScopedValues.with(SCREEN_TARGET => target) do
                withworkspace(code, request.session.id) do scope
                    isdefined(scope, :screen) || Core.eval(scope, :(const screen = $(TerminalScreen())))
                    isdefined(scope, :Tachikoma) || Core.eval(scope, :(const Tachikoma = $Tachikoma))
                    evaluatecode(scope, request.arguments.code)
                end
            end
        catch error
            error isa InterruptException && rethrow()
            trace = TOOL_TRACE[]
            trace === nothing || trace(:julia_error, failurefields(error, catch_backtrace()))
            (; error="Julia tool error: " * Base.invokelatest(sprint, showerror, error))
        finally
            active[] = false
        end
    end
    AgentSpec(merge(agent.plugins, (; code=callback)), merge(agent.settings, (; system, tools)))
end

function terminalsubmit(callback::Base.Fix1{typeof(submit),H}, model, text) where {H<:Host}
    host = callback.x
    parsed = Base.invokelatest(hoststate(host).agent.plugins.commands, text)
    parsed.name === :submit || return Base.invokelatest(dispatchcommand, host, Val(parsed.name), parsed.argument)
    generation = model.display.generation[]
    submit(host, UserMessage(parsed.argument); adapt=agent -> terminalagent(agent, model, generation))
end
