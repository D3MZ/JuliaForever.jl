struct TerminalFigure
    anchor::Int
    rows::Int
    draw::Function
    repair::InlineRepair
end

struct TerminalPanel
    layout::Function
    draw::Function
    repair::InlineRepair
end

TerminalPanel(layout, draw) = TerminalPanel(layout, draw, InlineRepair(true))

mutable struct TerminalDecoration
    scene::Scene{TerminalFigure,TerminalPanel}
    theme::Union{Nothing,Theme}
end
TerminalDecoration() = TerminalDecoration(Scene{TerminalFigure,TerminalPanel}(), nothing)

displaytheme(::Nothing) = nothing
displaytheme(decoration::TerminalDecoration) = decoration.theme

struct TerminalDisplay
    sessions::Dict{Symbol,TerminalDecoration}
    generation::Threads.Atomic{UInt}
    open::Threads.Atomic{Bool}
end
TerminalDisplay() = TerminalDisplay(Dict{Symbol,TerminalDecoration}(), Threads.Atomic{UInt}(0), Threads.Atomic{Bool}(true))

function resetdisplay!(model)
    Threads.atomic_add!(model.display.generation, UInt(1))
    foreach(id -> delete!(model.display.sessions, id), slots(model.views[model.selected]))
    empty!(model.transcript)
    "Restored the default terminal view."
end

displaytype(::TerminalFigure) = :inline
displaytype(::Pair{Symbol}) = :panel
displaytype(::Theme) = :theme

function tracedrender(draw, trace, kind)
    drawn = false
    function (args...)
        result = draw(args...)
        if !drawn
            drawn = true
            trace(:display_drawn, (; display_type=kind))
        end
        result
    end
end

traceddisplay(trace, update) = update
traceddisplay(trace, figure::TerminalFigure) = TerminalFigure(figure.anchor, figure.rows, tracedrender(figure.draw, trace, :inline), figure.repair)
traceddisplay(trace, (name, panel)::Pair{Symbol,TerminalPanel}) = name => TerminalPanel(panel.layout, tracedrender(panel.draw, trace, :panel), panel.repair)

function acceptdisplay!(model, notice)
    generation, update = notice.value
    trace = get(notice.value, 3, nothing)
    if generation != model.display.generation[]
        trace === nothing || invokelatest(trace, :display_dropped, (; display_type=displaytype(update), reason=:reset))
    else
        chat = get(get(model.views, notice.session, (;)), :chat, notice.chat)
        id = update isa TerminalFigure ? notice.session : chat
        decoration = get!(TerminalDecoration, model.display.sessions, id)
        applydisplay!(decoration, update)
        chat === model.selected && update isa TerminalFigure && invalidate!(model.transcript, id)
        trace === nothing || invokelatest(trace, :display_applied, (; display_type=displaytype(update)))
    end
    model
end

applydisplay!(decoration, update) = push!(decoration.scene, update)
applydisplay!(decoration, theme::Theme) = decoration.theme = theme

decoratedterminal(drawchat, model, frame, ::Nothing) = drawchat(model, frame, frame.area)
function decoratedterminal(drawchat, model, frame, decoration::TerminalDecoration)
    chat = frame.area
    panels = Iterators.filter(pair -> first(pair) !== :workspace, Iterators.reverse(decoration.scene.panels))
    for (_, panel) in Iterators.takewhile(_ -> Tachikoma.area(chat) > 0, panels)
        chat, area = invokelatest(panel.layout, chat)
        Tachikoma.area(area) > 0 && drawpanel!(model.performance, panel, frame, area)
    end
    Tachikoma.area(chat) == 0 ? frame : drawchat(model, frame, chat)
end

takeover(::Nothing) = nothing
function takeover(decoration::TerminalDecoration)
    panels = decoration.scene.panels
    position = findfirst(panel -> first(panel) === :workspace, panels)
    position === nothing ? nothing : last(panels[position])
end

function drawworkspace!(model, decoration, panel, frame, area)
    reset!(model.pointer)
    Tachikoma.area(area) > 0 && drawpanel!(model.performance, panel, frame, area)
    frame
end

function drawpanel!(monitor, panel, frame, area)
    repair = panel.repair
    rows = 1:area.height
    if repair.mode isa HoldInline
        paint!(repair, panel.draw, frame, area, rows)
    else
        firstpixel = length(frame.pixel_snapshots) + 1
        started = time_ns()
        Base.invokelatest(panel.draw, frame, area)
        if !iszero(monitor.budget)
            repair.streak, answer, stalled = observe!(monitor, time_ns() - started, :panel, repair.streak)
            stalled && recover!(repair, frame, area, rows, firstpixel, answer)
        end
    end
    nothing
end

include("visual.jl")

include("paper.jl")

function appendtools!(rows, snapshot, width, grouped)
    insert(text, style) = append!(rows.lines, wraprows(text, width, jfstyle(style)))
    function insertbutton(button)
        push!(rows.lines, Span[])
        push!(rows.buttons, length(rows.lines) => button)
    end
    function insertcard(card, inset)
        insertbutton(ActivityButton(snapshot, card.key, cardtext(snapshot, card), width; inset=min(inset, width - 1)))
        card.key in snapshot.expanded && append!(rows.lines, carddetails(card, width))
    end
    for row in sort!(collect(keys(snapshot.cards)))
        if !grouped
            insertcard(snapshot.cards[row], 0)
        elseif haskey(snapshot.groups, row)
            calls = snapshot.groups[row]
            button = ActivityButton(snapshot, calls, width)
            insertbutton(button)
            if button.key in snapshot.expanded
                foreach(callrow -> insertcard(snapshot.cards[callrow], 2), calls)
            end
            insert("", :text)
        end
    end
end

function drawfigure!(monitor, figure::TerminalFigure, frame, area, rows)
    repair = figure.repair
    if !(repair.mode isa ReportOnly)
        start = time_ns()
        paint!(repair, figure.draw, frame, area, rows)
        monitor.inline += time_ns() - start
    else
        pixels = length(frame.pixel_snapshots)
        start = time_ns()
        invokelatest(figure.draw, frame, area, rows)
        if !iszero(monitor.budget)
            duration = time_ns() - start
            kind = repair.native ? :graphics : :cells
            repair.streak, advice, stalled = observe!(monitor, duration, kind, repair.streak)
            stalled && recover!(repair, frame, area, rows, pixels + 1, advice)
        end
    end
    frame
end

function drawactivity!(pointer, buffer, buttons, views)
    (; area, offset) = pointer.viewport
    now = time_ns()
    start = searchsortedfirst(buttons, offset + 1; by=first)
    stop = searchsortedlast(buttons, offset + area.height; by=first)
    for i in start:stop
        row, control = buttons[i]
        y = area.y + row - offset - 1
        clock = activityclock(views, control.key)
        elapsed = clock === nothing ? "" : activitytime(clock, now)
        room = area.width - control.inset
        timer = textwidth(elapsed) < room ? textwidth(elapsed) : 0
        width = min(control.width, room - timer)
        slot = Rect(area.x + control.inset, y, width, 1)
        render(control.widget, slot, buffer)
        push!(pointer.buttons, control)
        timer > 0 && set_string!(buffer, right(slot) + 1, y, elapsed, tstyle(:text_dim); max_x=right(area))
    end
    buffer
end

function drawfigures!(monitor, frame, rect, offset, figures)
    visible(pair) = last(first(pair)) > offset && first(first(pair)) <= offset + rect.height
    for (rows, figure) in Iterators.filter(visible, figures)
        top = max(first(rows), offset + 1)
        bottom = min(last(rows), offset + rect.height)
        slot = Rect(rect.x, rect.y + top - offset - 1, rect.width, bottom - top + 1)
        drawfigure!(monitor, figure, frame, slot, (top - first(rows) + 1):(bottom - first(rows) + 1))
    end
    frame
end

drawtranscript!(model, snapshot, area, frame) = area.width > 0 && area.height > 0 ? drawtranscriptrows!(model, snapshot, area, frame) : frame

function drawtranscriptrows!(model, snapshot, area, frame)
    pane, pointer, cache = transcriptpane(model), model.pointer, model.transcript
    cell = cell_pixels()
    key = (snapshot.session, area.width, theme(), Tachikoma.graphics_protocol(), cell.w, cell.h)
    if cache.key !== key
        empty!(cache)
        cache.key = key
    end
    author = writer(model)
    rows = typeset!(cache, model, author.page, max(1, area.width - 1 - pane.show_scrollbar))
    gutter = pane.show_scrollbar && length(rows.lines) > area.height && area.width > 1
    set_content!(pane, rows.lines)
    pane.scrollbar_style = tstyle(:text_dim; dim=true)
    pane.scrollbar_thumb_style = tstyle(:primary)
    reveal!(pane, author, rows, area)
    render(pane, area, frame.buffer)
    rect = margin(area; right=Int(gutter))
    paint!(pointer, pane, TerminalViewport(snapshot.session, rect, pane.offset))
    drawactivity!(pointer, frame.buffer, rows.buttons, model.views)
    drawfigures!(model.performance, frame, rect, pane.offset, rows.figures)
    drawcursors!(model, frame.buffer, rows, pointer.viewport)
    pointer.viewport
end
