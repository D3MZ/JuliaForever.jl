struct StartPrompt
    text::String
    mask::BitMatrix
end

function StartPrompt(text)
    widget = Tachikoma.BigText(text)
    w, h = Tachikoma.intrinsic_size(widget)
    buffer = Tachikoma.Buffer(Tachikoma.Rect(1, 1, w, h))
    Tachikoma.render(widget, buffer.area, buffer)
    mask = BitMatrix([buffer.content[Tachikoma.buf_index(buffer, x, y)].char == '█' for y in 1:h, x in 1:w])
    StartPrompt(text, mask)
end

const PROMPT_WHITE = ColorRGB(0xff, 0xff, 0xff)
const PROMPT_SHADOW = ColorRGB(0x08, 0x06, 0x0d)

marked(mask, x, y) = checkbounds(Bool, mask, y, x) && @inbounds(mask[y, x])

function shade(color, mask, x, y, opacity)
    edge = marked(mask, x - 1, y) || marked(mask, x + 1, y) || marked(mask, x, y - 1) || marked(mask, x, y + 1)
    cast = marked(mask, x - 1, y - 1) || marked(mask, x - 1, y - 2) || marked(mask, x - 2, y - 1)
    falloff = 1 - cue(abs(y - (size(mask, 1) + 1) / 2), 2, 7, ease_in_out_quad)
    marked(mask, x, y) ? PROMPT_WHITE : color_lerp(color, PROMPT_SHADOW, max(0.92edge, 0.67cast, opacity * falloff))
end

function overlay!(frame, prompt::StartPrompt, palette)
    a, buf = frame.area, frame.buffer
    h, w = size(prompt.mask)
    if a.width >= w + 8 && a.height >= 9
        left = a.x + (a.width - w) ÷ 2
        top = 2a.y - 1 + (2a.height - h) ÷ 2
        lo, hi = max(a.y, (top - 5) ÷ 2), min(Tachikoma.bottom(a), (top + h + 7) ÷ 2)
        @inbounds for x in max(a.x, left - 10):min(Tachikoma.right(a), left + w + 9)
            gx = x - left + 1
            opacity = 0.19 * (1 - cue(max(1 - gx, gx - w, 0), 1, 10, ease_in_out_quad))
            for y in lo:hi
                index = Tachikoma.buf_index(buf, x, y)
                cell = buf.content[index]
                gy = 2y - top
                fg = shade(cell.style.fg::ColorRGB, prompt.mask, gx, gy, opacity)
                bg = shade(cell.style.bg::ColorRGB, prompt.mask, gx, gy + 1, opacity)
                buf.content[index] = block!(palette, fg, bg)
            end
        end
    else
        label = Tachikoma.truncate_to_width(prompt.text, a.width; ellipsis="")
        slot = Tachikoma.center(a, textwidth(label), 1)
        Tachikoma.set_string!(buf, slot.x, slot.y, label, Tachikoma.Style(fg=PROMPT_WHITE, bg=PROMPT_SHADOW, bold=true), slot)
    end
    nothing
end

function flashrow!(frame, y, color, energy, progress)
    buf, a = frame.buffer, frame.area
    center = a.x + (a.width - 1) / 2
    spread = travel(4, a.width / 2, progress)
    @inbounds for x in a.x:Tachikoma.right(a)
        offset = abs(x - center)
        if offset <= spread
            ix = Tachikoma.buf_index(buf, x, y)
            cell = buf.content[ix]
            current = cell.style.bg isa Tachikoma.NoColor ? Tachikoma.theme().bg : cell.style.bg
            bg = color_lerp(Tachikoma.to_rgb(current), color, energy * (1 - 0.45 * offset / spread))
            buf.content[ix] = Tachikoma.Cell(cell.char, restyle(cell.style; bg), cell.suffix)
        end
    end
    nothing
end

function flash!(frame, age, duration)
    a = frame.area
    if a.height > 0
        progress = cue(age, 0, duration, ease_out_cubic)
        energy = 1 - cue(age, 1, max(2, duration), ease_in_quad)
        flashrow!(frame, a.y, ColorRGB(0xa9, 0x55, 0xde), 0.31energy, min(1, 0.62 + progress))
        flashrow!(frame, max(a.y, Tachikoma.bottom(a) - 2), ColorRGB(0xec, 0xf9, 0xa8), 0.37energy, min(1, 0.44 + progress))
    end
    nothing
end
