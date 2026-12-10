import Tachikoma: ColorRGB, ColorRGBA, PixelCanvas, fill_pixel_rect!, pixel_line!, color_lerp, ease_in_quad, ease_out_quad, ease_in_out_quad, ease_out_cubic, ease_in_out_cubic, linear

const PRINT_SIZE = (384, 216)
const CLEAR_INK = ColorRGBA(0, 0, 0, 0)
ink(hex) = ColorRGBA((hex >> 16) & 0xff, (hex >> 8) & 0xff, hex & 0xff)
rgb(c::ColorRGBA) = ColorRGB(c.r, c.g, c.b)
inkcode(c::ColorRGB) = (UInt64(c.r) << 16) | (UInt64(c.g) << 8) | UInt64(c.b)

# Style stores boxed colors. Reuse a cell for each pair instead of boxing per pixel.
@inline function block!(palette, fg, bg)
    get!(palette, (inkcode(fg) << 24) | inkcode(bg)) do
        Tachikoma.Cell('▀', Tachikoma.Style(; fg, bg))
    end
end

cue(t, first, last, ease=linear) = ease(clamp((t - first) / (last - first), 0, 1))
travel(a, b, t) = muladd(b - a, t, a)

struct Pose{T}
    x::T
    y::T
    scale::T
end

Pose(x, y, scale) = Pose(promote(x, y, scale)...)
project(p::Pose, (x, y)) = (muladd(x - PRINT_SIZE[1] ÷ 2, p.scale, PRINT_SIZE[1] ÷ 2 + p.x), muladd(y - PRINT_SIZE[2] ÷ 2, p.scale, PRINT_SIZE[2] ÷ 2 + p.y))
compose(outer::Pose, inner::Pose) = Pose(muladd(inner.x, outer.scale, outer.x), muladd(inner.y, outer.scale, outer.y), outer.scale * inner.scale)

struct InkSurface{T}
    canvas::PixelCanvas
    crossings::Vector{T}
end

function InkSurface(pose::Pose)
    w, h = PRINT_SIZE
    canvas = PixelCanvas(w ÷ 4, h ÷ 8, fill(CLEAR_INK, h, w), w, h, w ÷ 2, h ÷ 2, CLEAR_INK, Tachikoma.Style(), CLEAR_INK)
    InkSurface(canvas, fill(zero(pose.scale), max(length(J_STENCIL), length(F_STENCIL))))
end

pixels(s::InkSurface) = s.canvas.pixels
stamp!(s, x, y, w, h, c) = fill_pixel_rect!(s.canvas, x, y, x + w - 1, y + h - 1, c)
stamp!(s, x, y, w, h, c, pose) = stamp!(s, round.(Int, project(pose, (x, y)))..., round(Int, w * pose.scale), round(Int, h * pose.scale), c)

function stroke!(s, a, b, color, pose)
    s.canvas.color = color
    pixel_line!(s.canvas, round.(Int, project(pose, a))..., round.(Int, project(pose, b))...)
end

function polygon!(s, points, color, pose=Pose(0, 0, 1))
    low, high = extrema(last, points)
    ylo = max(1, ceil(Int, last(project(pose, (0, low)))))
    yhi = min(PRINT_SIZE[2], ceil(Int, last(project(pose, (0, high)))) - 1)
    crosses = s.crossings
    @inbounds for y in ylo:yhi
        n = 0
        ax, ay = project(pose, last(points))
        for point in points
            bx, by = project(pose, point)
            if min(ay, by) <= y < max(ay, by)
                x = muladd((y - ay) / (by - ay), bx - ax, ax)
                n += 1
                j = n - 1
                while j > 0 && crosses[j] > x
                    crosses[j + 1] = crosses[j]
                    j -= 1
                end
                crosses[j + 1] = x
            end
            ax, ay = bx, by
        end
        for i in 1:2:n-1
            fill_pixel_rect!(s.canvas, ceil(Int, crosses[i]), y, ceil(Int, crosses[i + 1]) - 1, y, color)
        end
    end
    nothing
end

const J_STENCIL = ((102,62),(180,47),(172,66),(158,69),(148,116),(132,139),(100,147),(77,134),(71,116),(84,103),(106,101),(93,116),(104,125),(118,121),(128,109),(137,72),(115,77),(106,87),(91,88))
const F_STENCIL = ((177,73),(185,53),(267,41),(287,49),(271,66),(221,73),(212,86),(252,80),(244,98),(204,106),(191,132),(164,144),(168,126),(184,78))
const STENCIL_SLASH = ((108,158),(274,121),(290,124),(274,137),(168,155),(152,164),(77,174))
const FACE_DOTS = ((125,71),(131,71),(118,76),(124,76),(121,112),(127,112),(133,112),(116,117),(122,117),(128,117),(112,122),(118,122),(124,122),(241,56),(247,56),(232,61),(238,61),(244,61),(221,66),(227,66),(181,104),(187,104),(193,104),(180,109),(186,109),(192,109))
const INK_RAYS = (
    ((72, 52), (6, 21), 4, 0x8e68c4), ((61, 56), (31, 37), 2, 0xdcbced),
    ((95, 32), (71, 2), 3, 0xe3f39f), ((137, 29), (117, 9), 1, 0xed6389),
    ((256, 31), (301, 1), 3, 0x8e68c4), ((309, 34), (372, 9), 5, 0xbc82d9),
    ((329, 52), (383, 27), 2, 0xfb638a), ((341, 78), (385, 60), 2, 0xf0ffa2),
    ((50, 139), (0, 167), 4, 0x8053b5), ((63, 168), (5, 190), 5, 0xe34b83),
    ((114, 186), (68, 215), 4, 0xe0f170), ((158, 189), (129, 215), 2, 0x9e6cc6),
    ((270, 168), (322, 218), 3, 0xbb78cf), ((293, 160), (359, 201), 5, 0xe65b8b),
    ((318, 149), (377, 174), 4, 0xe2ed91), ((332, 146), (386, 159), 2, 0xa86bd0),
)
const INK_SPECKS = (
    (28, 32, 5, 2, 0xe86698), (52, 43, 3, 3, 0xe9f6a6), (77, 16, 5, 3, 0xb577d7),
    (148, 11, 3, 3, 0xe7f68a), (326, 18, 4, 2, 0xe7f68a), (342, 28, 6, 3, 0xec6490),
    (364, 45, 3, 3, 0xe9f6a6), (350, 64, 6, 3, 0xb577d7), (358, 80, 3, 3, 0xec6490),
    (35, 154, 3, 3, 0xb577d7), (38, 176, 6, 3, 0xeb628f), (66, 199, 3, 3, 0xe9f6a6),
    (107, 199, 6, 2, 0xb577d7), (290, 192, 6, 3, 0xe9f6a6), (310, 200, 4, 2, 0xeb628f),
    (354, 181, 3, 3, 0xb577d7), (372, 150, 6, 3, 0xeb628f), (344, 153, 3, 3, 0xe9f6a6),
)

function printpaper!(s, progress, camera)
    w, h = PRINT_SIZE
    enter = cue(progress, 0.04, 0.68, ease_out_cubic)
    sheet = compose(camera, Pose(-270 * (1 - enter), 43 * (1 - enter), 1))
    purple, edge = ink(0x36204d), ink(0x654381)
    polygon!(s, ((0,90),(254,23),(331,26),(373,47),(347,135),(130,203),(55,202),(13,178)), ink(0x211331), sheet)
    polygon!(s, ((0,83),(250,25),(318,27),(356,47),(336,128),(131,197),(73,194),(22,164)), purple, sheet)
    polygon!(s, ((0,83),(250,25),(318,27),(305,30),(245,29),(0,87)), edge, sheet)
    polygon!(s, ((338,49),(356,47),(336,128),(260,154),(315,125)), ink(0x492a68), sheet)
    polygon!(s, ((28,165),(108,168),(170,175),(131,197),(73,194)), ink(0x2e1a45), sheet)
    for i in 0:6
        stroke!(s, (34+5i, 81-i), (22+5i, 103-i), edge, sheet)
        stroke!(s, (324+5i, 140-2i), (312+5i, 157-2i), ink(0x644381), sheet)
    end
    p = pixels(s)
    @inbounds for x in 43:6:350, y in 41:6:185
        px, py = round.(Int, project(sheet, (x, y)))
        if 1 <= px <= w && 1 <= py <= h && p[py, px] == purple
            dim = mod(17x + 19y, 23) >= 6
            dots = dim ? 2 : 3
            stamp!(s, px, py, dots, dots, dim ? ink(0x4b2c65) : ink(0x51326b))
        end
    end
    for (x, y) in ((39,52),(330,177))
        stroke!(s, (x-6,y), (x+6,y), edge, sheet)
        stroke!(s, (x,y-6), (x,y+6), edge, sheet)
    end
end

function overprint!(s, layer, progress, pose, ::Val{:under})
    progress = cue(progress, 0.37, 1.25, ease_out_cubic)
    shadow = Pose(pose.x + travel(49, 13, progress), pose.y + travel(-6, 11, progress), pose.scale)
    fill!(pixels(layer), CLEAR_INK)
    polygon!(layer, J_STENCIL, ink(0xfe588a), shadow)
    polygon!(layer, F_STENCIL, ink(0xfe588a), shadow)
    polygon!(layer, STENCIL_SLASH, ink(0xe03b75), shadow)
    p, q = pixels(s), pixels(layer)
    w, h = PRINT_SIZE
    bound = travel(416, 18, progress)
    @inbounds for x in max(1, floor(Int, bound - 64)):w, y in 1:h
        c = q[y, x]
        if !iszero(c.a) && x + (y - h ÷ 2) * 0.48 >= bound
            p[y, x] = (x + y) % 12 < 3 && y > 103 ? ink(0xbe366e) : c
        end
    end
end

function overprint!(s, layer, progress, pose, ::Val{:face})
    w, h = PRINT_SIZE
    acid, light, shade = ink(0xe3fa64), ink(0xf5ffab), ink(0xb5cd3d)
    p, q = pixels(s), pixels(layer)
    fill!(q, CLEAR_INK)
    polygon!(layer, J_STENCIL, acid, pose)
    polygon!(layer, F_STENCIL, acid, pose)
    polygon!(layer, ((102,62),(180,47),(176,56),(98,72)), light, pose)
    polygon!(layer, ((185,53),(267,41),(287,49),(268,49),(180,63)), light, pose)
    polygon!(layer, ((77,133),(101,140),(132,133),(148,110),(148,116),(132,139),(100,147)), shade, pose)
    polygon!(layer, ((168,126),(191,124),(201,101),(248,92),(244,98),(204,106),(191,132),(164,144)), shade, pose)
    @inbounds for point in FACE_DOTS
        px, py = round.(Int, project(pose, point))
        1 <= px <= w && 1 <= py <= h && q[py, px] == acid && stamp!(layer, px, py, 2, 2, shade)
    end
    bound = travel(52, 369, ease_in_out_cubic(progress))
    @inbounds for x in 1:min(w, ceil(Int, bound + 66)), y in 1:h
        c = q[y, x]
        !iszero(c.a) && x + (y - h ÷ 2) * 0.36 <= bound && (p[y, x] = c)
    end
end

function slash!(s, progress, pose)
    reveal = cue(progress, 1.42, 1.88, ease_out_cubic)
    if reveal > 0
        swipe = Pose(pose.x - 14(1-reveal), pose.y + 18(1-reveal), pose.scale * reveal)
        polygon!(s, STENCIL_SLASH, ink(0xd0ea54), swipe)
        polygon!(s, ((94,167),(144,154),(251,133),(191,150),(115,169),(66,183)), ink(0x9cab3a), swipe)
        for (x, y, w, h, color) in ((63,154,7,3,0xd1e456),(54,149,3,3,0xfe588a),(74,160,6,3,0xfe588a),(56,171,9,3,0xd1e456),(315,91,6,3,0xe3fa64),(328,79,3,3,0xfe588a),(308,100,8,3,0xfe588a),(314,113,4,3,0xe3fa64),(300,109,3,3,0xe3fa64),(289,146,7,3,0xfe588a),(280,153,4,3,0xe3fa64),(77,80,3,3,0xfe588a),(64,86,8,3,0xe3fa64))
            stamp!(s, x, y, w, h, ink(color), swipe)
        end
    end
    nothing
end

function burst!(s, base, light, age)
    w, _ = PRINT_SIZE
    polygon!(s, ((0,139),(w+1,27),(w+1,71),(0,176)), color_lerp(base, ink(0x5d3077), 0.49light))
    polygon!(s, ((0,147),(w+1,34),(w+1,37),(0,150)), color_lerp(base, ink(0xb374c6), 0.48light))
    polygon!(s, ((0,196),(w+1,80),(w+1,83),(0,199)), color_lerp(base, ink(0x814281), 0.51light))
    for (a, b, width, color) in INK_RAYS
        dx, dy = (b .- a) .* (0.13age)
        x, y = a[1] + dx, a[2] + dy
        polygon!(s, ((x,y),(b[1]+dx,b[2]+dy),(x+3,y+width)), color_lerp(base, ink(color), 0.78light))
    end
end

function scatter!(s, light, age)
    w, h = PRINT_SIZE
    p = pixels(s)
    @inbounds for (x, y, width, height, color) in INK_SPECKS
        px = x + round(Int, (x - w ÷ 2) * age * 0.045)
        py = y + round(Int, (y - h ÷ 2) * age * 0.06)
        1 <= px <= w && 1 <= py <= h && stamp!(s, px, py, width, height, color_lerp(p[py, px], ink(color), 0.9light))
    end
end

function relight!(s, light, age)
    p = pixels(s)
    pale, crest = ink(0xffffdc), 141 + 24age
    @inbounds for x in axes(p, 2), y in axes(p, 1)
        c = p[y, x]
        if c.g >= 0xb0 && c.r >= 0xb0 && c.b < 0xc0
            rim = 1 - clamp(abs(x + y ÷ 3 - crest) / 78, 0, 1)
            p[y, x] = color_lerp(c, pale, light * (0.19 + 0.36rim))
        end
    end
end

struct Overprint{T}
    settings::IntroSettings
    camera::Pose{T}
    paper::InkSurface{T}
    stencil::InkSurface{T}
    palette::Dict{UInt64,Tachikoma.Cell}
end

function Overprint(settings)
    camera = Pose(0, -2, 0.96)
    Overprint(settings, camera, InkSurface(camera), InkSurface(camera), Dict{UInt64,Tachikoma.Cell}())
end

function paint!(art::Overprint, tick)
    (; hit_frames, hold_frames, recoil_frames) = art.settings
    # Frame-counted hit stop, then the recoil scaled to the approved seven-frame arc.
    anticipation = cue(tick, 0, hit_frames - 1, ease_in_quad) * (tick < hit_frames)
    age = 7cue(tick, hit_frames + hold_frames - 1, hit_frames + hold_frames - 1 + recoil_frames)
    impact = tick >= hit_frames
    strike = (1 - cue(age, 0, 3, ease_out_quad)) * impact
    recoil = cue(age, 1, 3, ease_out_quad) * (1 - cue(age, 3, 7, ease_out_cubic))
    light = (1 - cue(age, 0, 7, ease_out_cubic)) * impact
    camera = compose(Pose(-5anticipation + 8strike - 6recoil, 3anticipation - 4strike + 3recoil, 1 - 0.042anticipation + 0.19strike - 0.032recoil), art.camera)
    pose = compose(camera, Pose(8 + 3strike, 2 - 2strike, 1.15 + 0.07strike))
    s, layer = art.paper, art.stencil
    base = ink(0x140d22)
    fill!(pixels(s), color_lerp(base, ink(0x2e193b), 0.43light))
    light > 0 && burst!(s, base, light, age)
    printpaper!(s, travel(0.22, 0.68, cue(tick, 0, hit_frames / 2)), camera)
    if light > 0
        echo = Pose(pose.x - 14light, pose.y + 7light, pose.scale)
        rose = color_lerp(ink(0x512447), ink(0xc34e80), light)
        polygon!(s, J_STENCIL, rose, echo)
        polygon!(s, F_STENCIL, rose, echo)
    end
    overprint!(s, layer, travel(0.55, 1.25, cue(tick, 0, 5hit_frames / 8)), pose, Val(:under))
    overprint!(s, layer, cue(tick, hit_frames / 4, hit_frames), pose, Val(:face))
    slash!(s, travel(1.39, 1.88, cue(tick, hit_frames / 2, hit_frames)), pose)
    if light > 0
        relight!(s, light, age)
        scatter!(s, light, age)
    end
    nothing
end

function blit!(frame, art::Overprint)
    p, a, buf = pixels(art.paper), frame.area, frame.buffer
    w, h = PRINT_SIZE
    @inbounds for y in 1:a.height
        hi = clamp(round(Int, (y - 3/4) * h / a.height), 1, h)
        lo = clamp(round(Int, (y - 1/4) * h / a.height), 1, h)
        for x in 1:a.width
            px = clamp(round(Int, (x - 1/2) * w / a.width), 1, w)
            fg, bg = rgb(p[hi, px]), rgb(p[lo, px])
            index = Tachikoma.buf_index(buf, a.x + x - 1, a.y + y - 1)
            buf.content[index] = block!(art.palette, fg, bg)
        end
    end
    nothing
end
