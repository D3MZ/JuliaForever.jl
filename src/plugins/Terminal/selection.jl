const CellPoint = Tuple{Int,Int}

struct CellSelection
    anchor::CellPoint
    extent::CellPoint
end

struct PointerPress
    cell::CellPoint
    target::Union{Nothing,ActivityKey,String}
end

struct PointerDrag
    range::CellSelection
end

struct TerminalViewport
    session::Symbol
    area::Rect
    offset::Int
end

mutable struct TerminalPointer
    pane::Union{Nothing,ScrollPane}
    viewport::Union{Nothing,TerminalViewport}
    gesture::Union{Nothing,PointerPress,PointerDrag,CellSelection}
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

advance(state, action, cell, target) = (state, nothing)
advance(state, ::Val{mouse_press}, cell, target) = (PointerPress(cell, target), nothing)
advance(state::PointerPress, ::Val{mouse_drag}, cell, target) = (PointerDrag(CellSelection(state.cell, cell)), nothing)
advance(state::PointerDrag, ::Val{mouse_drag}, cell, target) = (PointerDrag(CellSelection(state.range.anchor, cell)), nothing)
advance(state::PointerDrag, ::Val{mouse_release}, cell, target) = (CellSelection(state.range.anchor, cell), nothing)
advance(state::PointerPress, ::Val{mouse_release}, cell, target) = cell == state.cell ? (nothing, isequal(target, state.target) ? target : nothing) : (CellSelection(state.cell, cell), nothing)

selection(::Union{Nothing,PointerPress}) = nothing
selection(state::PointerDrag) = state.range
selection(state::CellSelection) = state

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
    if event.shift || event.alt || event.ctrl
        release!(pane)
        pointer.gesture = nothing
    elseif handle_mouse!(pane, event)
        viewport!(pointer, nothing)
    else
        activate!(model, gesture!(model, pointer.viewport, event))
    end
    model
end

function gesture!(model, viewport::TerminalViewport, event)
    if event.button === mouse_left
        pointer = model.pointer
        inside = contains(viewport.area, event.x, event.y)
        if !inside && event.action === mouse_press
            pointer.gesture = nothing
        else
            click = event.action === mouse_press || (event.action === mouse_release && pointer.gesture isa PointerPress && pointer.gesture.cell === point(event))
            target = inside && click ? hit!(pointer, model.terminal, event) : nothing
            pointer.gesture, clicked = advance(pointer.gesture, Val(event.action), point(event), target)
            clicked
        end
    end
end

gesture!(model, ::Nothing, event) = nothing
activate!(model, ::Nothing) = model
activate!(model, key::ActivityKey) = tooltoggle!(model, key)

clip(cell, area) = (clamp(first(cell), area.y, bottom(area)), clamp(last(cell), area.x, Tachikoma.right(area)))

function selectionrow(buffer, area, row, left, right)

    start, stop = buf_index(buffer, left, row), buf_index(buffer, right, row)
    left -= left > area.x && buffer.content[start].char === WIDE_CHAR_PAD
    right += right < Tachikoma.right(area) && buffer.content[stop + 1].char === WIDE_CHAR_PAD
    Rect(left, row, right - left + 1, 1)
end

function selectionrows(buffer, area, range)
    start, stop = minmax(clip(range.anchor, area), clip(range.extent, area))
    left(row) = row == first(start) ? last(start) : area.x
    right(row) = row == first(stop) ? last(stop) : Tachikoma.right(area)
    (selectionrow(buffer, area, row, left(row), right(row)) for row in first(start):first(stop))
end

selectiontext(buffer, area, range) = join((Tachikoma.buffer_to_text(buffer, row) for row in selectionrows(buffer, area, range)), '\n')

restyle(style; fg=style.fg, bg=style.bg, underline=style.underline, hyperlink=style.hyperlink) = Style(; fg, bg, style.bold, style.dim, style.italic, underline, style.strikethrough, hyperlink)

highlight!(buffer, area, ::Nothing) = buffer
function highlight!(buffer, area, range::CellSelection)
    theme = Tachikoma.theme()
    for row in selectionrows(buffer, area, range), x in row.x:Tachikoma.right(row)
        index = buf_index(buffer, x, row.y)
        cell = buffer.content[index]
        buffer.content[index] = Cell(cell.char, restyle(cell.style; fg=theme.bg, bg=theme.primary), cell.suffix)
    end
    buffer
end
