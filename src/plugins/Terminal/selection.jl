const CellPoint = Tuple{Int,Int} # row, column in paint order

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

# Use the geometry that was drawn, not a scroll offset input may have changed.
struct TerminalViewport
    session::Symbol
    area::Tachikoma.Rect
    offset::Int
    targets::Dict{Int,ActivityKey}
end

mutable struct TerminalPointer
    pane::Union{Nothing,Tachikoma.ScrollPane}
    viewport::Union{Nothing,TerminalViewport}
    gesture::Union{Nothing,PointerPress,PointerDrag,CellSelection}
end
TerminalPointer() = TerminalPointer(nothing, nothing, nothing)

release!(::Nothing) = nothing
function release!(pane::Tachikoma.ScrollPane)
    # A pane that loses the mouse won't receive a real button-up.
    Tachikoma.handle_mouse!(pane, Tachikoma.MouseEvent(0, 0, Tachikoma.mouse_left, Tachikoma.mouse_release, false, false, false))
    nothing
end

function reset!(pointer::TerminalPointer)
    release!(pointer.pane)
    pointer.pane = nothing
    viewport!(pointer, nothing)
end

function paint!(pointer::TerminalPointer, pane, viewport)
    pointer.pane === pane || release!(pointer.pane)
    pointer.pane = pane
    viewport!(pointer, viewport)
end

sameview(a, b) = a === b
sameview(a::TerminalViewport, b::TerminalViewport) = (a.session, a.area, a.offset) === (b.session, b.area, b.offset)

function viewport!(pointer, viewport)
    sameview(pointer.viewport, viewport) || (pointer.gesture = nothing)
    pointer.viewport = viewport
    nothing
end

advance(state, action, cell, target) = (state, nothing)
advance(state, ::Val{Tachikoma.mouse_press}, cell, target) = (PointerPress(cell, target), nothing)
advance(state::PointerPress, ::Val{Tachikoma.mouse_drag}, cell, target) = (PointerDrag(CellSelection(state.cell, cell)), nothing)
advance(state::PointerDrag, ::Val{Tachikoma.mouse_drag}, cell, target) = (PointerDrag(CellSelection(state.range.anchor, cell)), nothing)
advance(state::PointerDrag, ::Val{Tachikoma.mouse_release}, cell, target) = (CellSelection(state.range.anchor, cell), nothing)
advance(state::PointerPress, ::Val{Tachikoma.mouse_release}, cell, target) = cell == state.cell ? (nothing, isequal(target, state.target) ? target : nothing) : (CellSelection(state.cell, cell), nothing)

selection(::Union{Nothing,PointerPress}) = nothing
selection(state::PointerDrag) = state.range
selection(state::CellSelection) = state

function hit(terminal, viewport, event)
    row = viewport.offset + event.y - viewport.area.y + 1
    get(() -> link(terminal, event), viewport.targets, row)
end

point(event) = (event.y, event.x)

mouse!(model, ::Nothing, event) = nothing
function mouse!(model, pane::Tachikoma.ScrollPane, event)
    pointer = model.pointer
    if event.shift || event.alt || event.ctrl
        release!(pane)
        pointer.gesture = nothing
    elseif Tachikoma.handle_mouse!(pane, event)
        viewport!(pointer, nothing)
    else
        gesture!(model, pointer.viewport, event)
    end
    nothing
end

function gesture!(model, viewport::TerminalViewport, event)
    if event.button === Tachikoma.mouse_left
        pointer = model.pointer
        inside = contains(viewport.area, event.x, event.y)
        if !inside && event.action === Tachikoma.mouse_press
            pointer.gesture = nothing
        else
            target = inside && event.action in (Tachikoma.mouse_press, Tachikoma.mouse_release) ? hit(model.terminal, viewport, event) : nothing
            pointer.gesture, clicked = advance(pointer.gesture, Val(event.action), point(event), target)
            activate!(model, clicked)
        end
    end
    nothing
end

gesture!(model, ::Nothing, event) = nothing
activate!(model, ::Nothing) = nothing
activate!(model, key::ActivityKey) = tooltoggle!(model, key)

clip(cell, area) = (clamp(first(cell), area.y, Tachikoma.bottom(area)), clamp(last(cell), area.x, Tachikoma.right(area)))

function cellindices(buffer, area, row, columns)
    left, right = first(columns), last(columns)
    start = Tachikoma.buf_index(buffer, left, row)
    stop = Tachikoma.buf_index(buffer, right, row)
    # A selection endpoint may land on either cell of a wide grapheme.
    start -= left > area.x && buffer.content[start].char === Tachikoma.WIDE_CHAR_PAD
    stop += right < Tachikoma.right(area) && buffer.content[stop + 1].char === Tachikoma.WIDE_CHAR_PAD
    start:stop
end

function cellrows(buffer, area, range)
    start, stop = minmax(clip(range.anchor, area), clip(range.extent, area))
    columns(row) = (row == first(start) ? last(start) : area.x):(row == first(stop) ? last(stop) : Tachikoma.right(area))
    (cellindices(buffer, area, row, columns(row)) for row in first(start):first(stop))
end

selectiontext(cells) = rstrip(join(Tachikoma.cell_glyph(cell) for cell in cells if cell.char !== Tachikoma.WIDE_CHAR_PAD))
selectiontext(buffer, area, range) = join((selectiontext(@view buffer.content[indices]) for indices in cellrows(buffer, area, range)), '\n')

function restyle(style; fg=style.fg, bg=style.bg, underline=style.underline, hyperlink=style.hyperlink)
    Tachikoma.Style(fg, bg, style.bold, style.dim, style.italic, underline, style.strikethrough, hyperlink)
end

highlight!(buffer, area, ::Nothing) = nothing
function highlight!(buffer, area, range::CellSelection)
    theme = Tachikoma.theme()
    for indices in cellrows(buffer, area, range), index in indices
        cell = buffer.content[index]
        buffer.content[index] = Tachikoma.Cell(cell.char, restyle(cell.style; fg=theme.bg, bg=theme.primary), cell.suffix)
    end
    nothing
end
