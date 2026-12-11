struct VisualSource
    label::String
    url::String
end

struct Bars{T<:Real}
    title::String
    scale::T
    unit::String
    labels::Vector{String}
    values::Vector{T}
    source::Union{Nothing,VisualSource}
end

struct GalleryImage
    asset::UUID
    caption::String
    alt::String
    source::Union{Nothing,VisualSource}
end

struct Gallery
    title::String
    images::Vector{GalleryImage}
end

struct VisualProblem
    message::String
end

const ReplyPart = Union{SubString{String},Bars,Gallery,VisualProblem}
const REPLY_FENCES = r"(?m)^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?$"
const VISUAL_FENCE = "```visual"

hasvisual(text) = occursin(VISUAL_FENCE, text)
visualfence(fence) = first(fence.captures[1]) == '`' && rstrip(fence.captures[2]) == "visual"
closes(fence, opener) = first(fence.captures[1]) == first(opener.captures[1]) &&
    length(fence.captures[1]) >= length(opener.captures[1]) && isempty(strip(fence.captures[2]))

function replyparts(text::String; live=false)
    parts = ReplyPart[]
    start = firstindex(text)
    opener = nothing
    for fence in (hasvisual(text) ? eachmatch(REPLY_FENCES, text) : ())
        if opener === nothing
            opener = fence
        elseif closes(fence, opener)
            if visualfence(opener)
                opener.offset > start && push!(parts, SubString(text, start, prevind(text, opener.offset)))
                body = SubString(text, opener.offset + ncodeunits(opener.match), prevind(text, fence.offset))
                push!(parts, parsevisual(body))
                start = fence.offset + ncodeunits(fence.match)
            end
            opener = nothing
        end
    end
    if opener !== nothing && visualfence(opener)
        before = SubString(text, start, prevind(text, opener.offset))
        live && return parts, before
        isempty(before) || push!(parts, before)
        push!(parts, VisualProblem("Incomplete visual"))
        start = nextind(text, lastindex(text))
    end
    parts, SubString(text, start)
end

function parsevisual(body)
    try
        visual(JSON.parse(body))
    catch error
        error isa Union{JSON.ParseError,ArgumentError} || rethrow()
        VisualProblem("Invalid visual JSON")
    end
end

visual(value) = VisualProblem("Expected a bars or gallery visual")
function visual(value::AbstractDict)
    kind = get(value, "type", nothing)
    kind == "bars" ? bars(value) : kind == "gallery" ? gallery(value) : VisualProblem("Expected a bars or gallery visual")
end

visualtext(value) = value isa String && !isempty(strip(value)) && !any(iscntrl, value)
visualnumber(value) = value isa Real && !(value isa Bool) && isfinite(value)
visualsource(::Nothing) = nothing
visualsource(value) = VisualProblem("Expected a source label and an HTTP(S) URL")
function visualsource(value::AbstractDict)
    label, url = get(value, "label", nothing), get(value, "url", nothing)
    visualtext(label) && url isa String && occursin(r"\Ahttps?://[^\s\x00-\x1f]+\z"i, url) ? VisualSource(label, url) : visualsource(missing)
end

barrow(row) = row isa AbstractVector && length(row) == 2 && visualtext(row[1]) && visualnumber(row[2])
function bars(value)
    title, scale, unit, rows = get(value, "title", nothing), get(value, "max", nothing), get(value, "unit", nothing), get(value, "rows", nothing)
    source = visualsource(get(value, "source", nothing))
    source isa VisualProblem && return source
    valid = visualtext(title) && visualnumber(scale) && scale > 0 && unit isa String && !any(iscntrl, unit) &&
        rows isa AbstractVector && !isempty(rows) && all(row -> barrow(row) && 0 <= row[2] <= scale, rows)
    valid || return VisualProblem("Bars need a title, unit, positive max, and label/value rows within the scale")
    number = foldl((type, row) -> promote_type(type, typeof(row[2])), rows; init=typeof(scale))
    Bars(title, convert(number, scale), unit, String[row[1] for row in rows], number[row[2] for row in rows], source)
end

barvalue(value, unit) = string(value, isempty(unit) || startswith(unit, '%') ? "" : " ", unit)

galleryimage(value) = VisualProblem("Images need an asset ID, caption, and alt text")
function galleryimage(value::AbstractDict)
    raw, caption, alt = get(value, "asset", nothing), get(value, "caption", nothing), get(value, "alt", nothing)
    asset = raw isa String ? tryparse(UUID, raw) : nothing
    source = visualsource(get(value, "source", nothing))
    source isa VisualProblem && return source
    asset isa UUID && visualtext(caption) && visualtext(alt) ? GalleryImage(asset, caption, alt, source) : galleryimage(missing)
end

function gallery(value)
    title, rows = get(value, "title", nothing), get(value, "images", nothing)
    visualtext(title) && rows isa AbstractVector && 1 <= length(rows) <= 2 || return VisualProblem("A gallery needs a title and one or two images")
    images = galleryimage.(rows)
    problem = findfirst(image -> image isa VisualProblem, images)
    problem === nothing ? Gallery(title, GalleryImage[images...]) : images[problem]
end

visualassets(session::Session) = Iterators.flatten(visualassets(event) for event in session.history)
visualassets(event) = Iterators.filter(isimage, attachments(event))
visualassets(event::ToolsCompleted) = Iterators.flatten(visualassets(result.value.preview) for result in event.results)
visualassets(asset::Asset) = isimage(asset) ? (asset,) : ()
visualassets(page::ImagePage) = visualassets(page.data)
visualassets(result::ShellImage) = Iterators.flatten(visualassets(page) for page in imagepages(result))
