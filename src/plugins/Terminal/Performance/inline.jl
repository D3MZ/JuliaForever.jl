struct InlineFrame
    buffer::Tachikoma.Buffer
    rows::UnitRange{Int}
end

mutable struct InlineRepair
    native::Bool
    mode::Union{ReportOnly,BufferInline,HoldInline}
    streak::Int
    last::Union{Nothing,InlineFrame}
    work::Union{Nothing,Task}
    advice::Union{Nothing,Channel{RepairAction}}
end

InlineRepair(native) = InlineRepair(native, ReportOnly(), 0, nothing, nothing, nothing)

function blit!(buffer::Tachikoma.Buffer, area, rows, image::InlineFrame)
    saved = image.buffer
    width = min(area.width, saved.area.width)
    for row in intersect(rows, image.rows)
        dest = Tachikoma.buf_index(buffer, area.x, area.y + row - first(rows))
        src = Tachikoma.buf_index(saved, saved.area.x, saved.area.y + row - first(image.rows))
        copyto!(buffer.content, dest, saved.content, src, width)
    end
    nothing
end

function capture(frame::Tachikoma.Frame, area, rows, firstpixel)
    buffer = Tachikoma.Buffer(area)
    for y in area.y:Tachikoma.bottom(area)
        dest = Tachikoma.buf_index(buffer, area.x, y)
        src = Tachikoma.buf_index(frame.buffer, area.x, y)
        copyto!(buffer.content, dest, frame.buffer.content, src, area.width)
    end
    # Kitty placements can refer to shared memory valid for just one frame.
    # Keep the visual in cells instead of replaying a stale graphics command.
    cell = Tachikoma.cell_pixels()
    for index in firstpixel:lastindex(frame.pixel_snapshots)
        y, x, pixels = frame.pixel_snapshots[index]
        width = min(Tachikoma.right(area) - x + 1, cld(size(pixels, 2), cell.w))
        height = min(Tachikoma.bottom(area) - y + 1, cld(size(pixels, 1), cell.h))
        if x >= area.x && y >= area.y && min(width, height) > 0
            image = Tachikoma.PixelImage(width, height; bg=Tachikoma.TRANSPARENT)
            Tachikoma.load_pixels!(image, pixels)
            Tachikoma.render(image, Tachikoma.Rect(x, y, width, height), buffer)
        end
    end
    InlineFrame(buffer, rows)
end

canbuffer(repair::InlineRepair) = !repair.native && (Threads.nthreads(:default) > 1 || Threads.threadpool() === :interactive)

function recover!(repair::InlineRepair, frame, area, rows, firstpixel, advice)
    repair.last = capture(frame, area, rows, firstpixel)
    repair.advice = advice
    repair.mode = canbuffer(repair) ? BufferInline() : HoldInline()
    nothing
end

function renderinline(draw, area, rows)
    buffer = Tachikoma.Buffer(area)
    frame = Tachikoma.Frame(buffer, area, Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    Base.invokelatest(draw, frame, area, rows)
    InlineFrame(buffer, rows)
end

function paint!(repair::InlineRepair, draw, frame, area, rows)
    answer = advice(repair.advice)
    if answer !== nothing
        answer isa HoldInline && (repair.mode = answer)
        repair.advice = nothing
    end
    work = repair.work
    if work !== nothing && istaskdone(work)
        if istaskfailed(work)
            repair.mode = HoldInline()
        else
            repair.last = fetch(work)::InlineFrame
        end
        repair.work = nothing
    end
    image = repair.last
    image === nothing || blit!(frame.buffer, area, rows, image)
    if repair.mode isa BufferInline && repair.work === nothing
        repair.work = Threads.@spawn :default renderinline(draw, area, rows)
    end
    nothing
end
