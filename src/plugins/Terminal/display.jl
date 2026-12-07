import Tachikoma

mutable struct TerminalFigure
    anchor::Int
    rows::Int
    draw::Function
    failed::Bool
end

struct TerminalPanel
    layout::Function
    draw::Function
end

mutable struct TerminalDecoration
    figures::Vector{TerminalFigure}
    panels::Vector{Pair{Symbol,TerminalPanel}}
    theme::Union{Nothing,Tachikoma.Theme}
    notice::String
end
TerminalDecoration() = TerminalDecoration(TerminalFigure[], Pair{Symbol,TerminalPanel}[], nothing, "")

# Only the terminal task mutates decorations. The generation protects a user's
# reset from late display requests issued by an already running turn.
struct TerminalDisplay
    sessions::Dict{Symbol,TerminalDecoration}
    generation::Threads.Atomic{UInt}
    open::Threads.Atomic{Bool}
end
TerminalDisplay() = TerminalDisplay(Dict{Symbol,TerminalDecoration}(), Threads.Atomic{UInt}(0), Threads.Atomic{Bool}(true))

function resetdisplay!(model)
    Threads.atomic_add!(model.display.generation, UInt(1))
    delete!(model.display.sessions, model.selected)
    "Restored the default terminal view."
end

displaytype(::TerminalFigure) = :inline
displaytype(::Pair{Symbol}) = :panel
displaytype(::Tachikoma.Theme) = :theme

function tracedrender(draw, trace, kind)
    drawn = false
    function (args...)
        result = try
            draw(args...)
        catch error
            trace(:display_failed, (; display_type=kind, failurefields(error, catch_backtrace())...))
            rethrow()
        end
        if !drawn
            drawn = true
            trace(:display_drawn, (; display_type=kind))
        end
        result
    end
end

traceddisplay(trace, update) = update
traceddisplay(trace, figure::TerminalFigure) = TerminalFigure(figure.anchor, figure.rows, tracedrender(figure.draw, trace, :inline), figure.failed)
traceddisplay(trace, (name, panel)::Pair{Symbol,TerminalPanel}) = name => TerminalPanel(panel.layout, tracedrender(panel.draw, trace, :panel))

function acceptdisplay!(model, notice)
    generation, update = notice.value
    trace = get(notice.value, 3, nothing)
    if generation != model.display.generation[]
        trace === nothing || Base.invokelatest(trace, :display_dropped, (; display_type=displaytype(update), reason=:reset))
        return
    end
    decoration = get!(TerminalDecoration, model.display.sessions, notice.session)
    applydisplay!(decoration, update)
    trace === nothing || Base.invokelatest(trace, :display_applied, (; display_type=displaytype(update)))
end

applydisplay!(decoration, figure::TerminalFigure) = push!(decoration.figures, figure)
applydisplay!(decoration, theme::Tachikoma.Theme) = decoration.theme = theme
function applydisplay!(decoration, entry::Pair{Symbol})
    index = findfirst(panel -> first(panel) === first(entry), decoration.panels)
    if last(entry) === nothing
        index === nothing || deleteat!(decoration.panels, index)
    elseif index === nothing
        push!(decoration.panels, entry)
    else
        decoration.panels[index] = entry
    end
end

function fitsdisplay(outer, inner)
    inner.width >= 0 && inner.height >= 0 && (Tachikoma.area(inner) == 0 ||
        (contains(outer, inner.x, inner.y) && contains(outer, Tachikoma.right(inner), Tachikoma.bottom(inner))))
end

function overlapdisplay(a, b)
    Tachikoma.area(a) > 0 && Tachikoma.area(b) > 0 &&
        max(a.x, b.x) <= min(Tachikoma.right(a), Tachikoma.right(b)) &&
        max(a.y, b.y) <= min(Tachikoma.bottom(a), Tachikoma.bottom(b))
end

function decoratedterminal(drawchat, model, frame)
    decoration = get(model.display.sessions, model.selected, nothing)
    decoration === nothing && return drawchat(model, frame, frame.area)
    theme = Tachikoma.theme()
    try
        decoration.theme === nothing || Tachikoma.set_theme!(decoration.theme)
        chat = frame.area
        for (name, panel) in Iterators.reverse(decoration.panels)
            Tachikoma.area(chat) == 0 && break
            try
                next, area = Base.invokelatest(panel.layout, chat)
                fitsdisplay(chat, next) && fitsdisplay(chat, area) && !overlapdisplay(next, area) ||
                    throw(ArgumentError("panel and chat must fit without overlapping"))
                Tachikoma.area(area) == 0 || Base.invokelatest(panel.draw, frame, area)
                chat = next
            catch error
                error isa InterruptException && rethrow()
                # Discard the incomplete frame, not the conversation or the TUI.
                empty!(frame.gfx_regions)
                empty!(frame.pixel_snapshots)
                Tachikoma.reset!(frame.buffer)
                applydisplay!(decoration, name => nothing)
                decoration.notice = "Panel :$name stopped; restored chat."
                chat = frame.area
                break
            end
        end
        Tachikoma.area(chat) == 0 ? nothing : drawchat(model, frame, chat)
    finally
        Tachikoma.set_theme!(theme)
    end
end

function transcriptcontent(activity, snapshot, figures, width, themed; now=time_ns())
    visual = Vector{Tachikoma.Span}[]
    positions = Pair{UnitRange{Int},TerminalFigure}[]
    targets = Dict{Int,ActivityKey}()
    function insert(text, style)
        appearance = jfstyle(style, themed)
        append!(visual, ([Tachikoma.Span(line, appearance)] for line in Tachikoma._wrap_content(String.(split(text, '\n')), width)))
    end
    function insertcard(card, indent)
        firstrow = length(visual) + 1
        insert(indent * cardtext(snapshot, card), :card)
        for wrapped in firstrow:length(visual)
            targets[wrapped] = card.key
        end
        card.key in snapshot.expanded && append!(visual, carddetails(card, width, themed))
    end
    function insertlines(rows)
        for row in rows
            card = get(snapshot.cards, row, nothing)
            if card === nothing
                style = snapshot.styles[row]
                if style === :assistant
                    append!(visual, replyrows(activity, snapshot.lines[row], width, themed))
                elseif style !== :tool_gap || !activity.grouped
                    insert(snapshot.lines[row], style)
                end
            elseif !activity.grouped
                insertcard(card, "")
            elseif haskey(snapshot.groups, row)
                calls = snapshot.groups[row]
                key = groupkey(snapshot, row)
                push!(visual, activitycaption(snapshot, calls, width, themed, now))
                targets[length(visual)] = key
                if key in snapshot.expanded
                    foreach(callrow -> insertcard(snapshot.cards[callrow], "  "), calls)
                end
                insert("", :text)
            end
        end
    end
    position = 0
    for figure in sort(collect(figures); by=figure -> figure.anchor)
        anchor = clamp(figure.anchor, position, length(snapshot.lines))
        insertlines((position + 1):anchor)
        rows = (length(visual) + 1):(length(visual) + figure.rows)
        push!(positions, rows => figure)
        append!(visual, (Tachikoma.Span[] for _ in rows))
        position = anchor
    end
    insertlines((position + 1):length(snapshot.lines))
    isempty(snapshot.streaming) || insert("│ " * replace(snapshot.streaming, '\n' => "\n│ "), :text)
    for (_, line) in snapshot.outbox
        insert(line, :user)
        insert("", :text)
    end
    visual, positions, targets
end

function drawfigure!(figure, frame, area, rows)
    if !figure.failed
        regions, pixels = length(frame.gfx_regions), length(frame.pixel_snapshots)
        try
            Base.invokelatest(figure.draw, frame, area, rows)
            return
        catch error
            error isa InterruptException && rethrow()
            resize!(frame.gfx_regions, regions)
            resize!(frame.pixel_snapshots, pixels)
            figure.failed = true
        end
    end
    Tachikoma.set_string!(frame.buffer, area.x, area.y, "[Inline view failed]", Tachikoma.tstyle(:text_dim); max_x=Tachikoma.right(area))
end

function drawtranscript!(model, snapshot, decoration, area, frame)
    pane, activity, pointer = transcriptpane(model), model.activity, model.pointer
    pane.scrollbar_style = Tachikoma.tstyle(:text_dim; dim=true)
    pane.scrollbar_thumb_style = Tachikoma.tstyle(:primary)
    (area.width > 0 && area.height > 0) || return
    figures = decoration === nothing ? () : decoration.figures
    themed = decoration !== nothing && decoration.theme !== nothing
    now = time_ns()
    visual, positions, targets = transcriptcontent(activity, snapshot, figures, area.width, themed; now)
    if pane.show_scrollbar && length(visual) > area.height && area.width > 1
        visual, positions, targets = transcriptcontent(activity, snapshot, figures, area.width - 1, themed; now)
    end
    draw = (buffer, rect, offset) -> begin
        viewport!(pointer, TerminalViewport(snapshot.session, rect, offset, targets))
        for (row, spans) in enumerate(view(visual, (offset + 1):min(offset + rect.height, length(visual))))
            x = rect.x
            for span in spans
                x > Tachikoma.right(rect) && break
                x = Tachikoma.set_string!(buffer, x, rect.y + row - 1, span.content, span.style; max_x=Tachikoma.right(rect))
            end
        end
        highlight!(buffer, rect, selection(pointer.gesture))
        for (rows, figure) in positions
            top = max(first(rows), offset + 1)
            bottom = min(last(rows), offset + rect.height)
            top > bottom && continue
            slot = Tachikoma.Rect(rect.x, rect.y + top - offset - 1, rect.width, bottom - top + 1)
            drawfigure!(figure, frame, slot, (top:bottom) .- (first(rows) - 1))
        end
    end
    pane.word_wrap = false
    pane.content = (draw, length(visual))
    Tachikoma.render(pane, area, frame.buffer)
    # ScrollPane needs the total for key/mouse navigation, but must not keep a Frame alive.
    pane.content = (Returns(nothing), length(visual))
    pointer.viewport
end
