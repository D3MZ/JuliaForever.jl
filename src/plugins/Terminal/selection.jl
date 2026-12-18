const CellPoint = Tuple{Int,Int}

struct PointerPress
    cell::CellPoint
    target::Union{Nothing,ActivityKey,String}
end

struct TerminalViewport
    session::Symbol
    area::Rect
    offset::Int
end

mutable struct TerminalPointer
    pane::Union{Nothing,ScrollPane}
    viewport::Union{Nothing,TerminalViewport}
    gesture::Union{Nothing,PointerPress}
    buttons::Vector{ActivityButton}
end
TerminalPointer() = TerminalPointer(nothing, nothing, nothing, ActivityButton[])

release!(::Nothing) = false
function release!(pane::ScrollPane)

    handle_mouse!(pane, MouseEvent(0, 0, mouse_left, mouse_release, false, false, false))
end

reset!(pointer::TerminalPointer) = paint!(pointer, nothing, nothing)

function paint!(pointer, pane, viewport)
    pointer.pane === pane || release!(pointer.pane)
    pointer.pane = pane
    viewport!(pointer, viewport)
end

sameview(a, b) = a === b
sameview(a::TerminalViewport, b::TerminalViewport) = (a.session, a.area, a.offset) === (b.session, b.area, b.offset)

function viewport!(pointer, viewport)
    sameview(pointer.viewport, viewport) || (pointer.gesture = nothing)
    pointer.viewport = viewport
    empty!(pointer.buttons)
end

point(event) = (event.y, event.x)
press(event) = MouseEvent(event.x, event.y, event.button, mouse_press, event.shift, event.alt, event.ctrl)

function hit!(pointer, terminal, event)
    click = press(event)
    index = findfirst(control -> handle_mouse!(control.widget, click), pointer.buttons)
    index === nothing ? link(terminal, event) : pointer.buttons[index].key
end

mouse!(model, ::Nothing, event) = model
function mouse!(model, pane::ScrollPane, event)
    pointer = model.pointer
    if event.alt || event.ctrl
        release!(pane)
        pointer.gesture = nothing
    elseif model.hotkeys === nothing && contains(pane.last_area, event.x, event.y) && turnpage!(model, pane, event)
        viewport!(pointer, nothing)
    elseif handle_mouse!(pane, event)
        viewport!(pointer, nothing)
    else
        activate!(model, gesture!(model, pointer.viewport, event))
    end
    model
end


function gesture!(model, viewport::TerminalViewport, event)
    pointer = model.pointer
    if event.button === mouse_left && contains(viewport.area, event.x, event.y)
        if event.action === mouse_press
            target = hit!(pointer, model.terminal, event)
            pointer.gesture = PointerPress(point(event), target)
            if isnothing(target)
                pick!(model, viewport, event, event.shift)
            end
        elseif !isnothing(pointer.gesture)
            press = pointer.gesture
            released = event.action === mouse_release
            released && (pointer.gesture = nothing)
            if released && press.cell === point(event)
                press.target
            else
                pick!(model, viewport, event, true)
            end
        end
    end
end

gesture!(model, ::Nothing, event) = nothing
activate!(model, ::Nothing) = model
activate!(model, key::ActivityKey) = tooltoggle!(model, key)

restyle(style; fg=style.fg, bg=style.bg, underline=style.underline, hyperlink=style.hyperlink) = Style(; fg, bg, style.bold, style.dim, style.italic, underline, style.strikethrough, hyperlink)


function pick!(model, viewport, event, extend)
    author = writer(model)
    line = viewport.offset + event.y - viewport.area.y + 1
    letter = address(model.transcript.paper, author.page, line, event.x - viewport.area.x)
    point!(author, letter; extend)
    nothing
end

function address(paper, page, line, x)
    i = min(searchsortedfirst(paper.ranges, line; lt=(range, index) -> last(range) < index), length(paper.ranges))
    range = paper.ranges[i]
    offsets = paper.offsets[clamp(line, first(range), last(range))]
    column = line > last(range) ? length(page.rows[i]) : line < first(range) ? 0 : offsets[min(x+1, length(offsets))]
    page.rows[i][column]
end

function coordinate(paper, letter)
    range = paper.ranges[letter.row]
    low, high = first(range), last(range)
    while low < high
        mid = (low + high + 1) ÷ 2
        if first(paper.offsets[mid]) <= letter.column
            low = mid
        else
            high = mid - 1
        end
    end
    offsets = paper.offsets[low]
    x = min(searchsortedfirst(offsets, letter.column), length(offsets)) - 1
    prefix = get(paper.lines[low], 1, nothing)
    inset = !isnothing(prefix) && (all(isspace, prefix.content) || endswith(prefix.content, "│ ")) ? textwidth(prefix.content) : 0
    low, max(x, inset)
end

function reveal!(pane, writer, paper, area)
    if writer.reveal || pane.last_area != area
        line, _ = coordinate(paper, writer.caret)
        pane.offset = max(0, clamp(pane.offset, line-area.height, line-1))
        pane.following = line == length(paper.lines)
        writer.reveal = false
    end
    pane.offset = min(pane.offset, max(0, length(paper.lines) - area.height))
end

function shade!(buffer, viewport, line, left, stop, color; underline=false)
    (; area, offset) = viewport
    y = area.y + line - offset - 1
    if area.y <= y <= bottom(area)
        for x in area.x+left:min(area.x+stop-1, Tachikoma.right(area))
            index = buf_index(buffer, x, y)
            cell = buffer.content[index]
            style = underline ? restyle(cell.style; fg=color, underline) : restyle(cell.style; fg=theme().bg, bg=color)
            buffer.content[index] = Cell(cell.char, style, cell.suffix)
        end
    end
end

function shade!(buffer, viewport, paper, a::Letter, b::Letter, color; underline=false)
    left, right = location(a) <= location(b) ? (a, b) : (b, a)
    start, from = coordinate(paper, left)
    stop, to = coordinate(paper, right)
    for line in max(start, viewport.offset+1):min(stop, viewport.offset+viewport.area.height)
        shade!(buffer, viewport, line, line == start ? from : 0, line == stop ? to : length(paper.offsets[line])-1, color; underline)
    end
end

function drawcursors!(model, buffer, paper, viewport)
    author = writer(model)
    palette = theme()
    tick = animations_enabled() ? time_ns() ÷ 100_000_000 : 0
    for line in paper.running
        y = viewport.area.y + line - viewport.offset - 1
        if viewport.area.width > 2 && viewport.area.y <= y <= bottom(viewport.area)
            glyph = SPINNER_BRAILLE[mod1(tick, length(SPINNER_BRAILLE))]
            set!(buffer, viewport.area.x, y, Cell(glyph, tstyle(:primary)))
        end
    end
    if isselected(author)
        shade!(buffer, viewport, paper, author.anchor, author.caret, palette.secondary)
    end
    colors = Iterators.filter(!=(palette.primary), (palette.warning, palette.secondary, palette.success, palette.error))
    localpos = coordinate(paper, author.caret)
    for (mark, color) in zip(values(model.client.peers), Iterators.cycle(colors))
        letter = get(author.page, mark.caret, nothing)
        if !isnothing(letter)
            line, x = coordinate(paper, letter)
            if mark.anchor != mark.caret
                anchor = get(author.page, mark.anchor, nothing)
                isnothing(anchor) || shade!(buffer, viewport, paper, anchor, letter, color; underline=true)
            end
            x += (line, x) == localpos
            shade!(buffer, viewport, line, x, x+1, color)
        end
    end
    if !commanding(model) && isnothing(model.voice)
        line, x = localpos
        shade!(buffer, viewport, line, x, x+1, palette.primary)
    end
end
