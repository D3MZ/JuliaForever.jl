struct StartPrompt
    cells::Vector{Cell}
end

function StartPrompt(text::AbstractString)
    buffer = Buffer(Rect(1, 1, textwidth(text), 1))
    set_string!(buffer, 1, 1, text, Style(fg=ink(0xffffff), bg=ink(0x140d22), bold=true))
    StartPrompt(buffer.content)
end

function overlay!(frame, prompt::StartPrompt)
    area, buffer = frame.area, frame.buffer
    if area.height > 0
        width = min(length(prompt.cells), area.width)
        width -= width < length(prompt.cells) && prompt.cells[width + 1].char === WIDE_CHAR_PAD
        slot = anchor(area, width, 1; v=:bottom)
        index = buf_index(buffer, slot.x, max(area.y, slot.y - 2))
        copyto!(buffer.content, index, prompt.cells, 1, width)
    end
    frame
end

function flash!(frame, age, duration)
    area, buffer = frame.area, frame.buffer
    energy = 0.3(1 - cue(age, 0, duration, ease_out_cubic))
    rows = area.height > 0 ? (area.y, max(area.y, bottom(area) - 2)) : ()
    for y in rows, x in area.x:right(area)
        index = buf_index(buffer, x, y)
        cell = buffer.content[index]
        color = y == area.y ? ink(0xa955de) : ink(0xecf9a8)
        base = cell.style.bg isa NoColor ? theme().bg : cell.style.bg
        bg = color_lerp(to_rgb(base), color, energy)
        buffer.content[index] = Cell(cell.char, restyle(cell.style; bg), cell.suffix)
    end
    frame
end
