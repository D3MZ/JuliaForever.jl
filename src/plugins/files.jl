using ImageMagick_jll: magick
import Unicode

struct FileTools
    root::String
end

@settings ReadSettings read(max_lines, record_lines, max_bytes, image_width, image_height, image_base64_bytes)

readsettings(settings::ReadSettings) = settings
function readsettings(values::NamedTuple)
    settings = ReadSettings(; values...)
    all(>(0), (settings.max_lines, settings.record_lines, settings.max_bytes, settings.image_width, settings.image_height, settings.image_base64_bytes)) &&
        settings.max_bytes < typemax(Int) || throw(ArgumentError("Read limits must be positive and leave room for a lookahead byte."))
    settings
end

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

function readpath(files, path)
    raw = fileuri(path)
    original = resolve(files, expanduser(raw))
    isfile(original) ? original : readvariant(files, raw, original)
end

function readvariant(files, raw, original)
    cleaned = replace(chopprefix(raw, "@"), r"[\u00A0\u2000-\u200A\u202F\u205F\u3000]" => " ")
    name = resolve(files, expanduser(cleaned))
    screenshot = replace(name, r" (AM|PM)\."i => m -> "\u202f" * chop(m; head=1, tail=0))
    decomposed = Unicode.normalize(name, :NFD)
    candidates = (name, screenshot, decomposed, replace(name, '\'' => '’'), replace(decomposed, '\'' => '’'))
    index = findfirst(isfile, candidates)
    index === nothing ? original : candidates[index]
end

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
    if offset < 0
        (; error="offset must be nonnegative. The first line is 1.")
    elseif rows < 0
        (; error="limit must be nonnegative.")
    else
        readpage(readpath(files, request.path), ReadFile(request.path, max(1, offset), rows), settings, assets)
    end
end

readfile(files, request::CropImage, settings, assets) = readpage(readpath(files, request.path), request, settings, assets)
readfile(files, request::ImageAsset, settings, ::Nothing) = (; error="Enable Attachments to publish an image.")
readfile(files, request::ImageAsset, settings, assets::Assets) = imageasset(readpage(readpath(files, request.path), request, settings, assets))

function readpage(path, request, settings, assets)
    open(path; lock=false) do input
        header = read(input, 32)
        seekstart(input)
        readpage(input, imagemime(header), header, basename(path), request, settings, assets)
    end
end

readpage(input, ::Nothing, header, name, ::CropImage, settings, assets) = (; error="$name is not a supported image.")
readpage(input, ::Nothing, header, name, ::ImageAsset, settings, assets) = (; error="Not a supported raster image: $name")
function readpage(input, ::Nothing, header, name, request::ReadFile, settings, assets)
    offset, rows = request.offset, request.limit
    if any(iszero, header)
        (; error="$name is not text or a supported image.")
    elseif seekline(input, offset)
        iszero(rows) ? TextPage(eof(input) ? "" : "[More lines. Continue with offset=$offset.]") : textpage(input, offset, rows, settings)
    else
        (; error="Offset $offset is beyond the end of $name.")
    end
end

function seekline(input, offset)
    skipped = 0
    for _ in Iterators.takewhile(_ -> !eof(input), 1:(offset - 1))
        copyuntil(devnull, input, UInt8('\n'))
        skipped += 1
    end
    skipped == offset - 1 && (offset == 1 || !eof(input) || newlineend(input))
end

function newlineend(input)
    skip(input, -1)
    read(input, UInt8) == 0x0a
end

function textpage(input, offset, rows, settings)
    cap = settings.max_bytes
    text = utf8(String(read(input, cap + 1)))
    stop, shown = pageend(codeunits(text), min(rows, settings.max_lines), cap)
    more = stop < ncodeunits(text) || !eof(input)
    if more && iszero(stop)
        TextPage("[Line $offset exceeds $cap bytes. Read a byte range with shell or skip with offset=$(offset + 1).]")
    else
        content = ncodeunits(text) <= cap && !more ? text : prefixbytes(text, min(stop, cap))
        TextPage(more ? "$(chomp(content))\n\n[Lines $(offset)–$(offset + shown - 1). Continue with offset=$(offset + shown).]" : content)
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
magickread(input, args...) = read(pipeline(ignorestatus(`$(magick()) $args`); stdin=input, stderr=devnull))

function dimensions(input, mime)
    fields = split(String(magickread(input, "identify", "-ping", "-format", "%w %h %[orientation]", rasterinput(mime))))
    length(fields) == 3 ? imageextent(tryparse(Int, fields[1]), tryparse(Int, fields[2]), fields[3]) : ()
end

imageextent(width, height, orientation) = ()
function imageextent(width::Int, height::Int, orientation)
    extent = orientation in ("LeftTop", "RightTop", "RightBottom", "LeftBottom") ? (height, width, orientation) : (width, height, orientation)
    min(width, height) > 0 ? extent : ()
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
    isempty(size) ? (; error="Cannot decode $name as $mime.") : readimage(input, size, mime, header, name, request, settings, assets)
end

function readimage(input, (width, height, orientation), mime, header, name, request, settings, assets)
    original = mime in ("image/png", "image/jpeg", "image/webp") && !animatedwebp(header) && orientation in ("Undefined", "TopLeft")
    imagepage(input, mime, name, (width, height), settings, assets; original)
end

function readimage(input, (width, height), mime, header, name, region::CropImage, settings, assets)
    (; x, y) = region
    w, h = region.width, region.height
    if w > 0 && h > 0 && 0 <= x <= width - w && 0 <= y <= height - h
        imagepage(input, mime, "$name region ($x,$y)", (w, h), settings, assets; region=("-crop", "$(w)x$(h)+$x+$y", "+repage"))
    else
        (; error="Crop must be inside $name ($(width)×$(height)) with positive width and height.")
    end
end

function imagepage(input::IO, mime, name, size, settings, assets; original=false, region=())
    extent = min.(size, (settings.image_width, settings.image_height))
    cap = settings.image_base64_bytes ÷ 4 * 3
    if original && extent == size && filesize(input) <= cap
        imagepage(assets, name, mime, read(input), size, size)
    else
        bytes = thumbnail(input, mime, extent, cap, region)
        isempty(bytes) ? (; error="$name could not be rendered within the inline image limits.") : imagepage(assets, name, "image/png", bytes, pngdimensions(bytes), size)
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
imageasset(failure::NamedTuple) = failure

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
    replacements = foldl((planned, entry) -> planedit!(planned, source, entry), pairs(edits); init=FileReplacement[])
    applyedits(source, replacements)
end

planedit!(failure::NamedTuple, source, entry) = failure
function planedit!(replacements::Vector{FileReplacement}, source, (index, edit))
    range = findfirst(edit.oldText, source)
    if isempty(edit.oldText)
        (; error="Edit $index needs nonempty oldText.")
    elseif isnothing(range)
        (; error="Edit $index did not match original text.")
    elseif isnothing(findnext(edit.oldText, source, nextind(source, first(range))))
        push!(replacements, FileReplacement(range, edit.newText))
    else
        (; error="Edit $index matched multiple times.")
    end
end

applyedits(source, failure::NamedTuple) = failure
function applyedits(source, replacements::Vector{FileReplacement})
    sort!(replacements; by=edit -> first(edit.range))
    valid = all(index -> first(replacements[index].range) >= nextind(source, last(replacements[index - 1].range)), 2:length(replacements))
    valid ? mergefiletext(source, replacements) : (; error="Edits overlap in original text.")
end

function mergefiletext(source, replacements)
    output = IOBuffer(; sizehint=ncodeunits(source))
    offset = firstindex(source)
    for edit in replacements
        write(output, SubString(source, offset, prevind(source, first(edit.range))), edit.text)
        offset = nextind(source, last(edit.range))
    end
    write(output, SubString(source, offset))
    String(take!(output))
end

function (files::FileTools)(::Val{:edit}; path, edits)
    target = realpath(readpath(files, path))
    source = read(target, String)
    isvalid(source) && !occursin('\0', source) ? saveedit(target, source, replacefiletext(source, edits), length(edits)) : (; error="Edit requires UTF-8 text.")
end

saveedit(target, source, result::NamedTuple, count) = result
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
    for item in items
        remaining(item, bytes) < 0 && break
        size = cost(item, shown)
        size > bytes && break
        bytes -= size
        shown += 1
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
