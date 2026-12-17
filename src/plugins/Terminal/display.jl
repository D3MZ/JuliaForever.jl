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

mutable struct TranscriptRows
    lines::Vector{Vector{Span}}
    figures::Vector{Pair{UnitRange{Int},Union{TerminalFigure,GalleryFigure}}}
    buttons::Vector{Pair{Int,ActivityButton}}
    committed::Int
    streaming::Union{String,StreamText}
    outbox::Vector{Pair{Symbol,String}}
end

mutable struct TerminalTranscript
    key::Union{Nothing,Tuple{Symbol,Int,Theme,Tachikoma.GraphicsProtocol,Int,Int}}
    layouts::Dict{Int,TranscriptRows}
    slots::Dict{Symbol,Dict{Int,TranscriptRows}}
    thumbnails::Dict{UUID,Union{Task,VisualThumbnail}}
end
TerminalTranscript() = TerminalTranscript(nothing, Dict{Int,TranscriptRows}(), Dict{Symbol,Dict{Int,TranscriptRows}}(), Dict{UUID,Union{Task,VisualThumbnail}}())
Base.empty!(transcript::TerminalTranscript) = (empty!(transcript.slots); empty!(transcript.layouts); transcript)
invalidate!(transcript, id) = (delete!(transcript.slots, id); empty!(transcript.layouts); transcript)

function wrap!(visual, text, width, style)
    append!(visual, wraprows(text, width, style))
    visual
end

struct TranscriptContent
    lines::Vector{String}
    styles::Vector{Symbol}
    cards::Dict{Int,ToolCard}
    groups::Dict{Int,Vector{Int}}
    labels::Dict{CardKey,String}
    expanded::Set{ActivityKey}
end

TranscriptContent(view) = TranscriptContent(view.lines, view.styles, view.cards, view.groups, view.labels, view.expanded)

function TranscriptRows(layout::ReplyLayout, snapshot::TranscriptContent, figures)
    width = layout.width
    activity = layout.activity
    visual = Vector{Span}[]
    positions = Pair{UnitRange{Int},Union{TerminalFigure,GalleryFigure}}[]
    buttons = Pair{Int,ActivityButton}[]
    insert(text, style) = wrap!(visual, text, width, jfstyle(style))
    function insertbutton(button)
        push!(visual, Span[])
        push!(buttons, length(visual) => button)
    end
    function insertcard(card, inset)
        insertbutton(ActivityButton(snapshot, card.key, cardtext(snapshot, card), width; inset=min(inset, width - 1)))
        card.key in snapshot.expanded && append!(visual, carddetails(card, width))
    end
    function insertlines(rows)
        for row in rows
            card = get(snapshot.cards, row, nothing)
            if card === nothing
                style = snapshot.styles[row]
                if style === :assistant
                    appendreply!(visual, positions, layout, snapshot.lines[row])
                elseif style !== :tool_gap || !activity.grouped
                    insert(snapshot.lines[row], style)
                end
            elseif !activity.grouped
                insertcard(card, 0)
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
    position = 0
    for figure in figures
        anchor = clamp(figure.anchor, position, length(snapshot.lines))
        insertlines((position + 1):anchor)
        rows = (length(visual) + 1):(length(visual) + figure.rows)
        push!(positions, rows => figure)
        append!(visual, (Span[] for _ in rows))
        position = anchor
    end
    insertlines((position + 1):length(snapshot.lines))
    TranscriptRows(visual, positions, buttons, length(visual), "", Pair{Symbol,String}[])
end

function tail!(rows, streaming, outbox, layout)
    if rows.streaming !== streaming || rows.outbox !== outbox
        rows.streaming = streaming
        rows.outbox = outbox
        resize!(rows.lines, rows.committed)
        while !isempty(rows.figures) && last(first(last(rows.figures))) > rows.committed
            pop!(rows.figures)
        end
        isempty(streaming) || appendreply!(rows.lines, rows.figures, layout, streaming; live=true)
        for (_, line) in outbox
            wrap!(rows.lines, line, layout.width, tstyle(:primary))
            wrap!(rows.lines, "", layout.width, tstyle(:text))
        end
    end
    rows
end

function slotrows!(model, id, width)
    layouts = get!(Dict{Int,TranscriptRows}, model.transcript.slots, id)
    layout = ReplyLayout(model.activity, Fix1(thumbnail!, model), width, Tachikoma.graphics_protocol())
    rows = get!(layouts, width) do
        decoration = get(model.display.sessions, id, nothing)
        figures = decoration === nothing ? () : decoration.scene.inline
        TranscriptRows(layout, TranscriptContent(model.views[id]), figures)
    end
    snapshot = model.views[id]
    tail!(rows, snapshot.streaming, snapshot.outbox, layout)
    rows
end

function Base.append!(rows::TranscriptRows, part::TranscriptRows)
    offset = length(rows.lines)
    append!(rows.lines, part.lines)
    append!(rows.figures, ((range .+ offset) => figure for (range, figure) in part.figures))
    append!(rows.buttons, (row + offset => button for (row, button) in part.buttons))
    rows
end

function transcriptrows!(model, width)
    id = model.selected
    if isempty(model.views[id].turns)
        slotrows!(model, id, width)
    else
        get!(model.transcript.layouts, width) do
            foldl((rows, slot) -> append!(rows, slotrows!(model, slot, width)), slots(model.views[id]); init=TranscriptRows([], [], [], 0, "", []))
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

    rows = transcriptrows!(model, area.width)
    gutter = pane.show_scrollbar && length(rows.lines) > area.height && area.width > 1
    gutter && (rows = transcriptrows!(model, area.width - 1))
    set_content!(pane, rows.lines)
    pane.scrollbar_style = tstyle(:text_dim; dim=true)
    pane.scrollbar_thumb_style = tstyle(:primary)

    pane.following && pane.last_area.height != area.height && (pane.offset = max(0, length(rows.lines) - area.height))
    render(pane, area, frame.buffer)
    rect = margin(area; right=Int(gutter))
    paint!(pointer, pane, TerminalViewport(snapshot.session, rect, pane.offset))
    drawactivity!(pointer, frame.buffer, rows.buttons, model.views)
    highlight!(frame.buffer, rect, selection(pointer.gesture))
    drawfigures!(model.performance, frame, rect, pane.offset, rows.figures)
    pointer.viewport
end
