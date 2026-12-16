using ImageMagick_jll: magick

struct FileTools
    root::String
end

@settings ReadSettings read(max_lines, record_lines, max_bytes, image_width, image_height, image_base64_bytes)

readsettings(settings::ReadSettings) = settings
readsettings(values::NamedTuple) = ReadSettings(; values...)

struct TextPage
    text::String
end

struct ImagePage{D}
    mime::String
    data::D
    note::String
end

Base.show(io::IO, value::TextPage) = print(io, value.text)
Base.show(io::IO, value::ImagePage) = print(io, value.note)

resolve(files::FileTools, path) = joinpath(files.root, path)
resolve(files::FileTools, ::Nothing) = files.root
function fileuri(path)
    match = Base.match(r"\Afile://(?:localhost)?(/.*)\z"s, path)
    match === nothing ? path : HTTP.unescapeuri(only(match.captures))
end

readpath(files, path) = resolve(files, expanduser(fileuri(path)))

@kwdef struct ReadFile <: Arguments
    path::String
    offset::Union{Nothing,Int} = nothing
    limit::Union{Nothing,Int} = nothing
end

@kwdef struct ImageAsset <: Arguments
    path::String
end

@kwdef struct CropImage <: Arguments
    path::String
    x::Int
    y::Int
    width::Int
    height::Int
end

(files::FileTools)(request) = files(Val(request.operation), request)
(files::FileTools)(operation, request) = files(operation; pairs(request.arguments)...)
function (files::FileTools)(operation::Union{Val{:read},Val{:crop},Val{:image_asset}}, request)
    agent = request.run.agent
    readfile(files, request.arguments, agent.settings.read, assetsource(get(agent.plugins, :assets, nothing)))
end

(files::FileTools)(::Val{:list}; path=".") = readdir(resolve(files, path))

isrecordfile(path) = lowercase(last(splitext(path))) in (".csv", ".tsv", ".jsonl", ".ndjson")
readrows(path, settings) = isrecordfile(path) ? min(settings.max_lines, settings.record_lines) : settings.max_lines

(files::FileTools)(::Val{:read}; path, offset=1, limit=nothing, settings=ReadSettings(), assets=nothing) = readfile(files, ReadFile(path, offset, limit), settings, assets)

function readfile(files, request::ReadFile, settings, assets)
    offset = something(request.offset, 1)
    rows = min(something(request.limit, settings.max_lines), readrows(request.path, settings))
    readpage(readpath(files, request.path), ReadFile(request.path, max(1, offset), rows), settings, assets)
end

readfile(files, request::CropImage, settings, assets) = readpage(readpath(files, request.path), request, settings, assets)
readfile(files, request::ImageAsset, settings, assets::Assets) = imageasset(readpage(readpath(files, request.path), request, settings, assets))

function readpage(path, request, settings, assets)
    open(path; lock=false) do input
        header = read(input, 32)
        seekstart(input)
        readpage(input, imagemime(header), header, basename(path), request, settings, assets)
    end
end

function readpage(input, ::Nothing, header, name, request::ReadFile, settings, assets)
    offset, rows = request.offset, request.limit
    for _ in Iterators.takewhile(_ -> !eof(input), 1:offset-1)
        copyuntil(devnull, input, UInt8('\n'))
    end
    iszero(rows) ? TextPage(eof(input) ? "" : "[More lines. Continue with offset=$offset.]") : textpage(input, offset, rows, settings)
end

function textpage(input, offset, rows, settings)
    cap = settings.max_bytes
    text = utf8(String(read(input, cap + 1)))
    stop, shown = pageend(codeunits(text), min(rows, settings.max_lines), cap)
    if stop == ncodeunits(text) && eof(input)
        TextPage(stop <= cap ? text : prefixbytes(text, cap))
    elseif iszero(stop)
        TextPage("[Line $offset exceeds $cap bytes. Read a byte range with shell or skip with offset=$(offset + 1).]")
    else
        content = prefixbytes(text, min(stop, cap))
        TextPage("$(chomp(content))\n\n[Lines $(offset)–$(offset + shown - 1). Continue with offset=$(offset + shown).]")
    end
end

function pageend(bytes, rows, cap)
    positions = Iterators.take(Iterators.filter(index -> bytes[index] == 0x0a, 1:min(length(bytes), cap + 1)), rows)
    stop, shown = foldl((state, index) -> (index, last(state) + 1), positions; init=(0, 0))
    shown == rows || length(bytes) > cap ? (stop, shown) : (length(bytes), shown)
end

utf8(text) = isvalid(text) ? text : map(c -> isvalid(c) ? c : '\ufffd', text)

rastertype(mime) = uppercase(last(split(mime, '/')))
rasterinput(mime) = rastertype(mime) * ":-[0]"
magickread(input, args...) = read(pipeline(`$(magick()) $args`; stdin=input))

function dimensions(input, mime)
    fields = split(String(magickread(input, "identify", "-ping", "-format", "%w %h %[orientation]", rasterinput(mime))))
    width, height = parse.(Int, fields[1:2])
    orientation = fields[3]
    orientation in ("LeftTop", "RightTop", "RightBottom", "LeftBottom") ? (height, width, orientation) : (width, height, orientation)
end

function thumbnail(input, mime, extent, cap, region=())
    width, height = extent
    bytes = magickread(input, rasterinput(mime), "-auto-orient", region..., "-thumbnail", "$(width)x$(height)>", "-colorspace", "sRGB", "-strip", "png:-")
    if length(bytes) <= cap
        bytes
    elseif max(width, height) > 1
        thumbnail(IOBuffer(bytes), "image/png", (max(1, width ÷ 2), max(1, height ÷ 2)), cap)
    else
        UInt8[]
    end
end

function pngdimensions(bytes)
    dimensions = reinterpret(UInt32, @view(bytes[17:24]))
    Int(ntoh(dimensions[1])), Int(ntoh(dimensions[2]))
end
animatedwebp(header) = length(header) >= 21 && signature(header, b"VP8X", 12) && !iszero(header[21] & 0x02)

function readpage(input, mime::String, header, name, request, settings, assets)
    size = dimensions(input, mime)
    seekstart(input)
    readimage(input, size, mime, header, name, request, settings, assets)
end

function readimage(input, (width, height, orientation), mime, header, name, request, settings, assets)
    original = mime in ("image/png", "image/jpeg", "image/webp") && !animatedwebp(header) && orientation in ("Undefined", "TopLeft")
    imagepage(input, mime, name, (width, height), settings, assets; original)
end

function readimage(input, (width, height), mime, header, name, region::CropImage, settings, assets)
    (; x, y) = region
    w, h = region.width, region.height
    imagepage(input, mime, "$name region ($x,$y)", (w, h), settings, assets; region=("-crop", "$(w)x$(h)+$x+$y", "+repage"))
end

function imagepage(input::IO, mime, name, size, settings, assets; original=false, region=())
    extent = min.(size, (settings.image_width, settings.image_height))
    cap = settings.image_base64_bytes ÷ 4 * 3
    if original && extent == size && filesize(input) <= cap
        imagepage(assets, name, mime, read(input), size, size)
    else
        bytes = thumbnail(input, mime, extent, cap, region)
        imagepage(assets, name, "image/png", bytes, pngdimensions(bytes), size)
    end
end

imagepayload(::Nothing, name, mime, bytes) = bytes
imagepayload(assets::Assets, name, mime, bytes) = store(assets, name, mime, bytes)

function imagepage(assets, name, mime, bytes, size, original)
    width, height = size
    resized = size == original ? "" : " Resized from $(original[1])×$(original[2]); map coordinates to original dimensions."
    ImagePage(mime, imagepayload(assets, name, mime, bytes), "Image $name [$mime, $(width)×$(height)].$resized")
end

imageasset(page::ImagePage) = page.data

function (files::FileTools)(::Val{:write}; path, content)
    target = resolve(files, path)
    mkpath(dirname(target))
    (; path, bytes=write(target, content))
end

struct FileReplacement
    range::UnitRange{Int}
    text::String
end

function replacefiletext(source, edits)
    replacements = [FileReplacement(only(findall(edit.oldText, source; overlap=true)), edit.newText) for edit in edits]
    input = IOBuffer(source)
    output = IOBuffer(; sizehint=ncodeunits(source))
    for edit in sort!(replacements; by=edit -> first(edit.range))
        write(output, read(input, first(edit.range) - 1 - position(input)), edit.text)
        seek(input, nextind(source, last(edit.range)) - 1)
    end
    write(output, input)
    String(take!(output))
end

function (files::FileTools)(::Val{:edit}; path, edits)
    target = realpath(readpath(files, path))
    source = read(target, String)
    saveedit(target, source, replacefiletext(source, edits), length(edits))
end

function saveedit(target, source, updated::String, count)
    if updated != source
        mktemp(dirname(target)) do temporary, io
            write(io, updated)
            close(io)
            chmod(temporary, filemode(target) & 0o777)
            Base.Filesystem.rename(temporary, target)
        end
    end
    (; path=target, edits=count, bytes=ncodeunits(updated))
end

paths(path) = isfile(path) ? (path,) : (joinpath(directory, name) for (directory, _, names) in walkdir(path) for name in names)

const FileMatch = @NamedTuple{path::String, line::Int, text::String}

struct FilePage{T}
    items::Vector{T}
    total::Int
    ref::String
end

Base.show(io::IO, page::FilePage) = print(io, tooloutput(page))
tooloutput(page::FilePage) = length(page.items) == page.total ? JSON.json(page.items) : JSON.json((; page.items, page.total, page.ref))

wirebound(text::String) = 2 + sum(byte -> 1 + 5 * (byte < 0x20) + (byte in (0x22, 0x5c)), codeunits(text); init=0)
wirebound(hit::FileMatch) = sizeof(raw"""{"path":,"line":,"text":}""") + wirebound(hit.path) + ndigits(hit.line) + wirebound(hit.text)

function pagebudget(cost, items, bytes)
    shown = 0
    size = isempty(items) ? 0 : cost(first(items), shown)
    while shown < length(items) && size <= bytes
        bytes -= size
        shown += 1
        shown < length(items) && (size = cost(items[shown + 1], shown))
    end
    shown, bytes
end

function preview(items::Vector{T}, object, bytes::Int) where {T<:Union{String,FileMatch}}
    total, ref = length(items), string(object)
    count, _ = pagebudget(items, bytes - ncodeunits(JSON.json((; items=(), total, ref)))) do item, shown
        wirebound(item) + !iszero(shown)
    end
    FilePage(count == total ? items : items[1:count], total, ref)
end

function (files::FileTools)(::Val{:search}; path, text)
    results = FileMatch[]
    foreach(file -> scan!(results, files.root, file, text), Iterators.filter(isfile, paths(readpath(files, path))))
    results
end

function scan!(results, root, file, text)
    open(file; lock=false) do io
        path = ""
        for (line, content) in enumerate(eachline(io))
            if occursin(text, content)
                isempty(path) && (path = relpath(file, root))
                push!(results, (; path, line, text=content))
            end
        end
        results
    end
end

component(::Type{FileTools}, options) = FileTools(options.root)
componentname(::Type{FileTools}) = :files
@kwdef struct WriteFile <: Arguments
    path::String
    content::String
end

@kwdef struct FileEdit <: Arguments
    oldText::String
    newText::String
end

@kwdef struct EditFile <: Arguments
    path::String
    edits::Vector{FileEdit}
end

@kwdef struct ListFiles <: Arguments
    path::Union{Nothing,String} = nothing
end

@kwdef struct SearchFiles <: Arguments
    path::String
    text::String
end

dependencies(tool::Capability{ImageAsset}) = (tool.owner, :assets)
componenttools(::Type{FileTools}) = capabilities(
    Capability(:files, :read, "Read UTF-8 text or images. Offset is a line number; 0 and 1 start at the top. Use the returned offset to page; process bulk CSV/TSV/JSONL data locally instead of paging through it.", ReadFile; execution=ParallelTools()),
    Capability(:files, :image_asset, "Register a local raster image for embedding in a reply gallery. Returns an asset ID without attaching pixels to model context.", ImageAsset; execution=ParallelTools()),
    Capability(:files, :crop, "Inspect a region of a local raster image without modifying it or needing an external crop command. Pixel x and y start at zero at the oriented top left; width and height are in pixels.", CropImage; execution=ParallelTools()),
    Capability(:files, :write, "Write a UTF-8 file.", WriteFile),
    Capability(:files, :edit, "Replace exact, unique, nonoverlapping text against the original UTF-8 file.", EditFile),
    Capability(:files, :list, "List directory files; omitted path selects the workspace.", ListFiles; execution=ParallelTools()),
    Capability(:files, :search, "Find literal text in a UTF-8 file or directory tree.", SearchFiles; execution=ParallelTools()),
)
