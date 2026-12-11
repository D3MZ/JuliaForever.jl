struct ReplyLayout{A,F}
    activity::A
    asset::F
    width::Int
    graphics::Tachikoma.GraphicsProtocol
end

struct VisualThumbnail
    id::UUID
    pixels::Matrix{ColorRGBA}
end

terminalassets(model) = assetsource(get(terminalplugins(model.submit), :assets, nothing))

function thumbnail!(model, id)
    store = terminalassets(model)
    for slot in terminalslots(model.chat, model.selected), asset in model.views[slot].assets
        asset.id == id && return thumbnail!(model, store, asset)
    end
    missing
end

thumbnail!(model, ::Nothing, asset) = missing
function thumbnail!(model, store::Assets, asset)
    get!(model.transcript.thumbnails, asset.id) do
        size = terminalsettings(model.submit).terminal.thumbnail_size
        spawn_task!(model.activity.jobs, :visual_thumbnail) do
            VisualThumbnail(asset.id, terminalimage(pathofasset(store, asset), asset.mime, size))
        end
        nothing
    end
end

primethumbnails!(model, notice, ::Val) = nothing
function primethumbnails!(model, notice, ::Val{:commit})
    if Tachikoma.graphics_protocol() !== gfx_none
        store = terminalassets(model)
        for event in notice.value.events, asset in visualassets(event)
            thumbnail!(model, store, asset)
        end
    end
    nothing
end

function terminalimage(path, mime, size)
    bytes = isfile(path) ? open(path; lock=false) do io
        magickread(io, rasterinput(mime), "-auto-orient", "-thumbnail", "$(size)x$(size)>", "-colorspace", "sRGB", "-depth", "8", "-format", "%w %h\n", "-write", "info:-", "rgba:-")
    end : UInt8[]
    isempty(bytes) && return Matrix{ColorRGBA}(undef, 0, 0)
    input = IOBuffer(bytes)
    width, height = parse.(Int, split(readline(input)))
    permutedims(reshape(reinterpret(ColorRGBA, read(input)), width, height))
end

function appendreply!(lines, figures, layout, text; live=false)
    !live && !hasvisual(text) && return append!(lines, replyrows(layout.activity, text, layout.width))
    parts, tail = replyparts(text; live)
    for part in parts
        appendvisual!(lines, figures, layout, part)
    end
    if !isempty(tail)
        if live
            for row in eachsplit(tail, '\n')
                visualrow!(lines, layout.width, [Span(row, tstyle(:text))])
            end
        else
            appendvisual!(lines, figures, layout, tail)
        end
    end
    lines
end

function appendvisual!(lines, figures, layout, text::AbstractString)
    prose = strip(text)
    isempty(prose) || append!(lines, replyrows(layout.activity, String(prose), layout.width))
    lines
end

visualrail() = Span("│ ", tstyle(:text_dim))

function visualrow!(lines, width, parts)
    inner = max(1, width - 2)
    for row in wraprows([parts], inner)
        push!(lines, width > 2 ? [visualrail(); row] : row)
    end
    lines
end

function appendvisual!(lines, figures, layout, problem::VisualProblem)
    visualrow!(lines, layout.width, [Span(problem.message, tstyle(:warning))])
end

sourceline(::Nothing) = Span[]
sourceline(source::VisualSource) = [Span(source.label, Style(; fg=theme().primary, hyperlink=source.url, underline=true))]

function appendvisual!(lines, figures, layout, chart::Bars)
    width = layout.width
    inner = max(1, width - 2)
    visualrow!(lines, width, Span[])
    visualrow!(lines, width, [Span(chart.title, tstyle(:text_bright; bold=true))])
    for (label, value) in zip(chart.labels, chart.values)
        number = barvalue(value, chart.unit)
        spaces = max(1, inner - textwidth(label) - textwidth(number))
        visualrow!(lines, width, [Span(label * repeat(" ", spaces), tstyle(:text)), Span(number, tstyle(:text_bright; bold=true))])
        filled = round(Int, inner * (value / chart.scale))
        visualrow!(lines, width, [Span(repeat("━", filled), tstyle(:primary; bold=true)), Span(repeat("─", inner - filled), tstyle(:border))])
    end
    chart.source === nothing || visualrow!(lines, width, sourceline(chart.source))
    visualrow!(lines, width, Span[])
end

struct GalleryRaster
    pixels::Matrix{ColorRGBA}
    rect::Rect
    cached::RefValue{Union{Nothing,Tuple{UnitRange{Int},PixelImage}}}
end

struct GalleryFigure
    images::Vector{GalleryRaster}
end

function GalleryRaster(pixels, left, width, height)
    cell = cell_pixels()
    ph, pw = size(pixels)
    w = min(width, max(1, round(Int, height * cell.h * pw / (cell.w * ph))))
    h = min(height, max(1, round(Int, w * cell.w * ph / (cell.h * pw))))
    rect = Rect(left + (width - w) ÷ 2, 1 + (height - h) ÷ 2, w, h)
    GalleryRaster(pixels, rect, Ref{Union{Nothing,Tuple{UnitRange{Int},PixelImage}}}(nothing))
end

function drawfigure!(monitor, figure::GalleryFigure, frame, area, rows)
    started = time_ns()
    for image in figure.images
        drawphoto!(frame, area, rows, image)
    end
    monitor.inline += time_ns() - started
    frame
end

function drawphoto!(frame, area, rows, image)
    rect, pixels, cached = image.rect, image.pixels, image.cached
    top, stop = max(rect.y, first(rows)), min(bottom(rect), last(rows))
    top > stop && return nothing
    visible = (top - rect.y + 1):(stop - rect.y + 1)
    if cached[] === nothing || first(cached[]) != visible
        widget = PixelImage(rect.width, length(visible); bg=TRANSPARENT)
        ph = size(pixels, 1)
        start = (first(visible) - 1) * ph ÷ rect.height + 1
        stop = max(start, last(visible) * ph ÷ rect.height)
        load_pixels!(widget, pixels[start:stop, :])
        cached[] = (visible, widget)
    end
    render(last(cached[]), Rect(area.x + rect.x, area.y + top - first(rows), rect.width, length(visible)), frame)
    nothing
end

photostatus(::Nothing) = "Loading image… "
photostatus(::Missing) = "Image unavailable. "
photostatus(::VisualThumbnail) = "Image could not be decoded. "

function imagecaption(image, width, alt)
    rows = wraprows(image.caption, width, tstyle(:text_bright; bold=true))
    isempty(alt) || append!(rows, wraprows(alt, width, tstyle(:text_dim)))
    image.source === nothing || append!(rows, wraprows([sourceline(image.source)], width))
    rows
end

function appendgallery!(lines, figures, layout, images, inset, gap)
    count = length(images)
    width = max(1, (layout.width - inset - (count - 1) * gap) ÷ count)
    cell = cell_pixels()
    height = max(1, round(Int, width * cell.w * (2//3) / cell.h))
    raster = GalleryRaster[]
    pending = false
    captions = map(enumerate(images)) do (index, image)
        if layout.graphics === gfx_none
            alt = image.alt
        else
            thumb = layout.asset(image.asset)
            pending |= thumb === nothing
            if thumb isa VisualThumbnail && !isempty(thumb.pixels)
                push!(raster, GalleryRaster(thumb.pixels, inset + (index - 1) * (width + gap), width, height))
                alt = ""
            else
                alt = photostatus(thumb) * image.alt
            end
        end
        imagecaption(image, width, alt)
    end
    if pending || !isempty(raster)
        start = length(lines)
        push!(figures, (start + 1:start + height) => GalleryFigure(raster))
        append!(lines, ([visualrail()] for _ in 1:height))
    end
    for row in 1:maximum(length, captions)
        spans = inset == 2 ? Span[visualrail()] : Span[Span(repeat(" ", inset), RESET)]
        for (index, caption) in enumerate(captions)
            content = get(caption, row, Span[])
            append!(spans, content)
            if index < count
                padding = width - sum(span -> textwidth(span.content), content; init=0) + gap
                push!(spans, Span(repeat(" ", max(0, padding)), RESET))
            end
        end
        push!(lines, spans)
    end
end

function appendvisual!(lines, figures, layout, gallery::Gallery)
    width = layout.width
    visualrow!(lines, width, Span[])
    visualrow!(lines, width, [Span(gallery.title, tstyle(:text_bright; bold=true))])
    inset = min(2, width - 1)
    gap = 2
    if length(gallery.images) == 2 && 2 * maximum(image -> textwidth(image.caption), gallery.images) + inset + gap <= width
        appendgallery!(lines, figures, layout, gallery.images, inset, gap)
    else
        for image in gallery.images
            appendgallery!(lines, figures, layout, (image,), inset, gap)
        end
    end
    visualrow!(lines, width, Span[])
end
