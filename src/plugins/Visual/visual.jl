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

const ReplyPart = Union{SubString{String},Bars,Gallery}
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
                start = fence.offset + ncodeunits(fence.match)
                part = try
                    parsevisual(body)
                catch err
                    err isa KeyError || rethrow()
                    # Preserve incomplete visuals as fenced text.
                    SubString(text, opener.offset, prevind(text, start))
                end
                push!(parts, part)
            end
            opener = nothing
        end
    end
    stop = live && !isnothing(opener) && visualfence(opener) ? prevind(text, opener.offset) : lastindex(text)
    parts, SubString(text, start, stop)
end

function parsevisual(body)
    value = JSON.parse(body)
    visual(Val(Symbol(value["type"])), value)
end

visualsource(::Nothing) = nothing
function visualsource(value)
    url = match(r"\Ahttps?://[^\s\x00-\x1f]+\z"i, value["url"]).match
    VisualSource(sanitize(value["label"]), url)
end

function visual(::Val{:bars}, value)
    rows, scale = value["rows"], value["max"]
    number = foldl((type, row) -> promote_type(type, typeof(row[2])), rows; init=typeof(scale))
    Bars(sanitize(value["title"]), convert(number, scale), sanitize(value["unit"]), String[sanitize(row[1]) for row in rows],
        number[row[2] for row in rows], visualsource(get(value, "source", nothing)))
end

barvalue(value, unit) = string(value, isempty(unit) || startswith(unit, '%') ? "" : " ", unit)

galleryimage(row) = GalleryImage(UUID(row["asset"]), sanitize(row["caption"]), sanitize(row["alt"]), visualsource(get(row, "source", nothing)))
visual(::Val{:gallery}, value) = Gallery(sanitize(value["title"]), GalleryImage[galleryimage(row) for row in value["images"]])

visualassets(session::Session) = Iterators.flatmap(visualassets, events(session))
visualassets(event) = Iterators.filter(isimage, attachments(event))
visualassets(event::ToolsCompleted) = Iterators.flatten(visualassets(result.value.preview) for result in event.results)
visualassets(asset::Asset) = isimage(asset) ? (asset,) : ()
visualassets(page::ImagePage) = visualassets(page.data)
visualassets(result::ShellImage) = Iterators.flatten(visualassets(page) for page in imagepages(result))
