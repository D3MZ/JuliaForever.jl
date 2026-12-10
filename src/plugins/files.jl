using ImageMagick_jll: magick
import Unicode

struct FileTools
    root::String
end

Base.@kwdef struct ReadSettings
    max_lines::Int = DEFAULTS.read.max_lines
    max_bytes::Int = DEFAULTS.read.max_bytes
    image_width::Int = DEFAULTS.read.image_width
    image_height::Int = DEFAULTS.read.image_height
    image_base64_bytes::Int = DEFAULTS.read.image_base64_bytes
end

readsettings(settings::ReadSettings) = settings
function readsettings(values::NamedTuple)
    settings = ReadSettings(; values...)
    all(>(0), (settings.max_lines, settings.max_bytes, settings.image_width, settings.image_height, settings.image_base64_bytes)) &&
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
function fileuri(path)
    if startswith(path, "file://localhost/")
        HTTP.unescapeuri(chopprefix(path, "file://localhost"))
    elseif startswith(path, "file:///")
        HTTP.unescapeuri(chopprefix(path, "file://"))
    else
        path
    end
end

function readpath(files, path)
    raw = fileuri(path)
    original = resolve(files, expanduser(raw))
    isfile(original) && return original
    cleaned = replace(chopprefix(raw, "@"), r"[\u00A0\u2000-\u200A\u202F\u205F\u3000]" => " ")
    name = resolve(files, expanduser(cleaned))
    screenshot = replace(name, r" (AM|PM)\."i => m -> "\u202f" * chop(m; head=1, tail=0))
    decomposed = Unicode.normalize(name, :NFD)
    for candidate in (name, screenshot, decomposed, replace(name, '\'' => '’'), replace(decomposed, '\'' => '’'))
        isfile(candidate) && return candidate
    end
    original
end

(files::FileTools)(request) = files(Val(request.operation), request)
(files::FileTools)(operation, request) = files(operation; request.arguments...)
(files::FileTools)(operation::Val{:read}, request) = files(operation; request.arguments..., settings=get(request, :read_settings, ReadSettings()), assets=get(request, :assets, nothing))

(files::FileTools)(::Val{:list}; path=".") = readdir(resolve(files, path))

function (files::FileTools)(::Val{:read}; path, start_line=1, end_line=nothing, offset=start_line, limit=nothing, settings=ReadSettings(), assets=nothing)
    firstline = max(1, something(offset, start_line, 1))
    rows = something(limit, isnothing(end_line) ? settings.max_lines : max(0, end_line - firstline + 1))
    rows < 0 && return (; error="limit must be nonnegative.")
    target = readpath(files, path)
    open(target; lock=false) do input
        header = read(input, 32)
        seekstart(input)
        readpage(input, imagemime(header), header, basename(target), firstline, rows, settings, assets)
    end
end

function readpage(input, ::Nothing, header, name, offset, rows, settings, assets)
    any(iszero, header) && return (; error="$name is not text or a supported image.")
    for skipped in 1:(offset - 1)
        eof(input) && return (; error="Offset $offset is beyond the end of $name.")
        copyuntil(devnull, input, UInt8('\n'))
    end
    if offset > 1 && eof(input)
        skip(input, -1)
        read(input, UInt8) == 0x0a || return (; error="Offset $offset is beyond the end of $name.")
    end
    iszero(rows) && return TextPage(eof(input) ? "" : "[More lines in file. Use offset=$offset to continue.]")
    cap = settings.max_bytes
    text = utf8(String(read(input, cap + 1)))
    stop, shown = pageend(codeunits(text), min(rows, settings.max_lines), cap)
    more = stop < ncodeunits(text) || !eof(input)
    if more && iszero(stop)
        TextPage("[Line $offset exceeds the $cap-byte limit. Read a byte range with the shell, or use offset=$(offset + 1) to skip it.]")
    else
        content = ncodeunits(text) <= cap && !more ? text : prefixbytes(text, min(stop, cap))
        TextPage(more ? "$(chomp(content))\n\n[Showing lines $(offset)–$(offset + shown - 1). Use offset=$(offset + shown) to continue.]" : content)
    end
end

function pageend(bytes, rows, cap)
    stop, shown = 0, 0
    for index in 1:min(length(bytes), cap + 1)
        if bytes[index] == 0x0a
            stop, shown = index, shown + 1
            shown == rows && return stop, shown
        end
    end
    length(bytes) <= cap ? (length(bytes), shown) : (stop, shown)
end

utf8(text) = isvalid(text) ? text : map(c -> isvalid(c) ? c : '\ufffd', text)

rastertype(mime) = uppercase(last(split(mime, '/')))
rasterinput(mime) = rastertype(mime) * ":-[0]"
magickread(input, args...) = read(pipeline(ignorestatus(`$(magick()) $args`); stdin=input, stderr=devnull))

function dimensions(input, mime)
    fields = split(String(magickread(input, "identify", "-ping", "-format", "%w %h %[orientation]", rasterinput(mime))))
    length(fields) == 3 || return nothing
    width, height = tryparse(Int, fields[1]), tryparse(Int, fields[2])
    (width === nothing || height === nothing || min(width, height) < 1) && return nothing
    orientation = fields[3]
    orientation in ("LeftTop", "RightTop", "RightBottom", "LeftBottom") ? (height, width, orientation) : (width, height, orientation)
end

function thumbnail(input, mime, extent, cap)
    width, height = extent
    bytes = magickread(input, rasterinput(mime), "-auto-orient", "-thumbnail", "$(width)x$(height)>", "-colorspace", "sRGB", "-strip", "png:-")
    if isempty(bytes)
        nothing
    elseif length(bytes) <= cap
        bytes
    elseif max(width, height) > 1
        thumbnail(IOBuffer(bytes), "image/png", (max(1, width ÷ 2), max(1, height ÷ 2)), cap)
    end
end

function pngdimensions(bytes)
    dimensions = reinterpret(UInt32, @view(bytes[17:24]))
    Int(ntoh(dimensions[1])), Int(ntoh(dimensions[2]))
end
animatedwebp(header) = length(header) >= 21 && signature(header, codeunits("VP8X"), 12) && !iszero(header[21] & 0x02)

function readpage(input, mime::String, header, name, offset, rows, settings, assets)
    size = dimensions(input, mime)
    size === nothing && return (; error="Could not decode $name as $mime.")
    width, height, orientation = size
    seekstart(input)
    extent = min(width, settings.image_width), min(height, settings.image_height)
    cap = settings.image_base64_bytes ÷ 4 * 3
    original = mime in ("image/png", "image/jpeg", "image/webp") && !animatedwebp(header) && orientation in ("Undefined", "TopLeft") &&
        extent == (width, height) && filesize(input) <= cap
    original && return imagepage(assets, name, mime, read(input), (width, height), (width, height))
    bytes = thumbnail(input, mime, extent, cap)
    bytes === nothing ? (; error="Could not fit $name within the inline image limits.") : imagepage(assets, name, "image/png", bytes, pngdimensions(bytes), (width, height))
end

imagepayload(::Nothing, name, mime, bytes) = bytes
imagepayload(assets::Assets, name, mime, bytes) = store(assets, name, mime, bytes)

function imagepage(assets, name, mime, bytes, size, original)
    width, height = size
    resized = size == original ? "" : " Resized from $(original[1])×$(original[2]); scale coordinates back to the original dimensions."
    ImagePage(mime, imagepayload(assets, name, mime, bytes), "Read image $name [$mime, $(width)×$(height)].$resized")
end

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
    replacements = FileReplacement[]
    for (index, edit) in pairs(edits)
        isempty(edit.oldText) && return (; error="Edit $index needs nonempty oldText.")
        range = findfirst(edit.oldText, source)
        isnothing(range) && return (; error="Edit $index did not match the original text.")
        isnothing(findnext(edit.oldText, source, nextind(source, first(range)))) || return (; error="Edit $index matched more than once.")
        push!(replacements, FileReplacement(range, edit.newText))
    end
    output = IOBuffer(; sizehint=ncodeunits(source))
    offset = firstindex(source)
    for edit in sort!(replacements; by=edit -> first(edit.range))
        first(edit.range) >= offset || return (; error="Edits overlap in the original text.")
        write(output, SubString(source, offset, prevind(source, first(edit.range))), edit.text)
        offset = nextind(source, last(edit.range))
    end
    write(output, SubString(source, offset))
    String(take!(output))
end

function (files::FileTools)(::Val{:edit}; path, edits)
    target = realpath(readpath(files, path))
    source = read(target, String)
    isvalid(source) && !occursin('\0', source) || return (; error="Edit requires a UTF-8 text file.")
    updated = replacefiletext(source, edits)
    saveedit(target, source, updated, length(edits))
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

function (files::FileTools)(::Val{:search}; path, text)
    results = @NamedTuple{path::String, line::Int, text::String}[]
    foreach(file -> scan!(results, files.root, file, text), Iterators.filter(isfile, paths(readpath(files, path))))
    results
end

function scan!(results, root, file, text)
    open(file; lock=false) do io
        hits = Iterators.filter(hit -> occursin(text, last(hit)), enumerate(eachline(io)))
        search!(results, root, file, Iterators.peel(hits))
    end
end

search!(results, root, file, ::Nothing) = nothing

function search!(results, root, file, matches::Tuple)
    hit, remaining = matches
    path = relpath(file, root)
    push!(results, result(path, hit))
    foreach(hit -> push!(results, result(path, hit)), remaining)
end

result(path, (line, text)) = (; path, line, text)

builtin!(:files, options -> FileTools(options.root); name="Files", description="Read, write, edit, list, and search workspace files.", category="Tools",
    tools=(
        read=ToolSpec(:read, "Read a local text file or image (JPEG, PNG, GIF, WebP, BMP). Images are sent as attachments. Text reads are bounded; follow the continuation offset if needed.", parameters((path=STRINGPROPERTY, offset=(type="integer", description="One-based starting line"), limit=(type="integer", minimum=0, description="Maximum lines to read"), start_line=INTEGERPROPERTY, end_line=INTEGERPROPERTY); required=(:path,)), arguments -> Invocation{:files}(:read, arguments)),
        write=ToolSpec(:write, "Write a UTF-8 file.", parameters((path=STRINGPROPERTY, content=STRINGPROPERTY)), arguments -> Invocation{:files}(:write, arguments)),
        edit=ToolSpec(:edit, "Replace exact, unique text in an existing UTF-8 file. All edits match the original file and must not overlap.", parameters((path=STRINGPROPERTY, edits=(type="array", items=parameters((oldText=STRINGPROPERTY, newText=STRINGPROPERTY))))), arguments -> Invocation{:files}(:edit, arguments)),
        list=ToolSpec(:list, "List files in a directory (defaults to the workspace).", parameters((path=STRINGPROPERTY,); required=()), arguments -> Invocation{:files}(:list, arguments)),
        search=ToolSpec(:search, "Find literal text in a UTF-8 file or recursively under a directory.", parameters((path=STRINGPROPERTY, text=STRINGPROPERTY)), arguments -> Invocation{:files}(:search, arguments)),
    ))
