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
    caption::Union{Nothing,String}
    alt::String
    source::Union{Nothing,VisualSource}
end

struct Gallery
    title::Union{Nothing,String}
    images::Vector{GalleryImage}
end

const ReplyPart = Union{SubString{String},Bars,Gallery}
const REPLY_FENCES = r"(?m)^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?$"
const VISUAL_FENCE = "```visual"

hasvisual(text) = occursin(VISUAL_FENCE, text)
visualfence(fence) = first(fence.captures[1]) == '`' && rstrip(fence.captures[2]) == "visual"
closes(fence, opener) = first(fence.captures[1]) == first(opener.captures[1]) &&
    length(fence.captures[1]) >= length(opener.captures[1]) && isempty(strip(fence.captures[2]))

replyparts(text::StringView; live=false) = replyparts(String(text); live)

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

galleryimage(row) = GalleryImage(UUID(row["asset"]), gallerytext(get(row, "caption", nothing)), sanitize(row["alt"]), visualsource(get(row, "source", nothing)))
gallerytext(::Nothing) = nothing
gallerytext(text) = sanitize(text)

function visual(::Val{:gallery}, value)
    title = gallerytext(get(value, "title", nothing))
    Gallery(title, GalleryImage[galleryimage(row) for row in value["images"]])
end

function visualassets(session::Session)
    assets = Asset[]
    for event in events(session)
        if event isa ToolsCompleted
            images!(assets, getfield(event, :results))
        elseif event isa Union{UserMessage,Followup}
            append!(assets, visualassets(event))
        end
    end
    assets
end

# Journal batches have a different tuple type for every combination of tool results.
@nospecializeinfer function images!(assets, @nospecialize(results::Tuple))
    for i in 1:length(results)
        result = getfield(results, i)
        value = getfield(getfield(result, :value), :preview)
        if value isa Union{Asset,ImagePage,ShellImage}
            append!(assets, visualassets(value))
        end
    end
    assets
end

visualassets(event) = Iterators.filter(isimage, attachments(event))
@nospecializeinfer visualassets(@nospecialize(event::ToolsCompleted)) = images!(Asset[], getfield(event, :results))
visualassets(asset::Asset) = isimage(asset) ? (asset,) : ()
visualassets(page::ImagePage) = visualassets(page.data)
visualassets(result::ShellImage) = Iterators.flatten(visualassets(page) for page in imagepages(result))
