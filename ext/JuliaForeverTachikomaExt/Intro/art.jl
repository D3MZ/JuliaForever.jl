import Tachikoma: ColorRGB, color_lerp, ease_out_cubic, linear

ink(hex) = ColorRGB((hex >> 16) & 0xff, (hex >> 8) & 0xff, hex & 0xff)
cue(t, first, last, ease=linear) = ease(clamp((t - first) / (last - first), 0, 1))
marked(mask, x, y) = checkbounds(Bool, mask, y, x) && @inbounds(mask[y, x])
letter(mask, x, y) = marked(mask, floor(Int, x + size(mask, 2) / 2) + 1, floor(Int, y + size(mask, 1) / 2) + 1)
block!(palette, fg, bg) = get!(() -> Cell('▀', Style(; fg, bg)), palette, (fg, bg))

function glyphmask(text)
    widget = BigText(text)
    width, height = intrinsic_size(widget)
    buffer = Buffer(Rect(1, 1, width, height))
    render(widget, buffer.area, buffer)
    BitMatrix([buffer.content[buf_index(buffer, x, y)].char == '█' for y in 1:height, x in 1:width])
end

mutable struct Overprint
    settings::IntroSettings
    mask::BitMatrix
    palette::Dict{Tuple{ColorRGB,ColorRGB},Cell}
    cells::Vector{Cell}
    size::Tuple{Int,Int}
    tick::Int
end
Overprint(settings) = Overprint(settings, glyphmask("JF"), Dict{Tuple{ColorRGB,ColorRGB},Cell}(), Cell[], (0, 0), -1)

function printmotion(settings, tick)
    enter = cue(tick, 0, settings.hit_frames - 1, ease_out_cubic)
    impact = (tick >= settings.hit_frames) * (1 - cue(tick, settings.hit_frames + settings.hold_frames - 1, settled(settings), ease_out_cubic))
    (; enter, impact, scale=0.88 + 0.12enter + 0.12impact)
end

function printcolor(mask, x, y, motion)
    (; enter, impact, scale) = motion
    u, v = (x + 0.28y) / scale + 1.4(1 - enter), y / scale
    halfheight, halfwidth = size(mask) ./ 2
    paper = (abs(u) / (halfwidth + 1.2))^8 + (abs(v) / (halfheight + 0.7))^8
    wipe = (2enter - 1) * (halfwidth + 1)
    dot = mod(floor(Int, 6u) + 17floor(Int, 6v), 23) < 2
    if letter(mask, u, v) && u <= wipe
        light = round(clamp((halfheight - v) / (2halfheight) + 0.2impact - 0.18dot, 0, 1) * 8) / 8
        color_lerp(ink(0xb5cd3d), ink(0xf5ffab), light)
    elseif letter(mask, u - 0.14, v - 0.14) && u <= wipe + 0.14
        ink(0x91a437)
    elseif letter(mask, u - 0.42 - 0.3(1 - enter), v - 0.3)
        ink(0xf4578d)
    elseif abs(v - halfheight - 0.4) < 0.09 && abs(u) < halfwidth + 0.2 && u <= wipe
        ink(0xd0ea54)
    elseif paper < 1
        ink(paper > 0.75 ? 0x654381 : dot ? 0x51326b : 0x36204d)
    elseif impact > 0 && 4 < hypot(x, y) < 6.8 && abs(sin(11atan(y, x) + 0.2hypot(x, y))) < 0.065
        color_lerp(ink(0x140d22), ink(0xb478c9), impact)
    else
        ink(0x140d22)
    end
end

function paint!(art::Overprint, width, height, tick)
    resize!(art.cells, width * height)
    unit = max(1, min(width / 12, height / 4))
    motion = printmotion(art.settings, tick)
    @inbounds for row in 1:height, column in 1:width
        x = (column - (width + 1) / 2) / unit
        y = (2row - height - 1.5) / unit
        fg = printcolor(art.mask, x, y, motion)
        bg = printcolor(art.mask, x, y + 1 / unit, motion)
        art.cells[(row - 1) * width + column] = block!(art.palette, fg, bg)
    end
    art.size = (width, height)
    art.tick = tick
    art
end

function blit!(frame, art::Overprint, tick=settled(art.settings))
    area, buffer = frame.area, frame.buffer
    (; width, height) = area
    (art.tick != tick || art.size != (width, height)) && paint!(art, width, height, tick)
    for row in 0:(height - 1)
        dst = buf_index(buffer, area.x, area.y + row)
        copyto!(buffer.content, dst, art.cells, row * width + 1, width)
    end
    frame
end
