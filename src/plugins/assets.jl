using UUIDs: UUID, uuid4
using Base64: base64encode, base64decode

struct Assets
    directory::String
end

struct Asset
    id::UUID
    name::String
    mime::String
end

struct AttachedMessage
    text::String
    files::Vector{Asset}
end

assetsource(::Any) = nothing
assetsource(assets::Assets) = assets
const ASSET_SOURCE = ScopedValues.ScopedValue{Union{Nothing,Assets}}(nothing)

pathofasset(assets, asset) = joinpath(assets.directory, string(asset.id))
Base.read(assets::Assets, asset::Asset) = read(pathofasset(assets, asset))
assetbytes(::Nothing, asset) = nothing
assetbytes(assets::Assets, asset) = isfile(pathofasset(assets, asset)) ? read(assets, asset) : nothing

function store(assets, name, mime, bytes)
    asset = Asset(uuid4(), String(name), String(mime))
    mkpath(assets.directory; mode=0o700)
    write(pathofasset(assets, asset), bytes)
    asset
end

signature(bytes, prefix, offset=0) = length(bytes) >= offset + length(prefix) && all(i -> bytes[offset + i] == prefix[i], eachindex(prefix))

function imagemime(bytes)
    if signature(bytes, b"\x89PNG\r\n\x1a\n")
        "image/png"
    elseif signature(bytes, b"\xff\xd8\xff")
        "image/jpeg"
    elseif signature(bytes, b"RIFF") && signature(bytes, b"WEBP", 8)
        "image/webp"
    elseif signature(bytes, b"GIF87a") || signature(bytes, b"GIF89a")
        "image/gif"
    elseif length(bytes) >= 26 && signature(bytes, b"BM") && bytes[15] in (12, 40, 52, 56, 64, 108, 124) && iszero(bytes[16] | bytes[17] | bytes[18])
        "image/bmp"
    end
end

function assetmime(bytes)
    mime = imagemime(bytes)
    if mime !== nothing
        mime
    elseif signature(bytes, b"%PDF-")
        "application/pdf"
    elseif isvalid(String, bytes) && !any(==(0x00), bytes)
        "text/plain"
    else
        "application/octet-stream"
    end
end

isimage(asset) = asset.mime in ("image/png", "image/jpeg", "image/webp", "image/gif")
store(assets, name, bytes) = store(assets, name, assetmime(bytes), bytes)

attachments(event) = ()
attachments(event::UserMessage{AttachedMessage}) = event.content.files
attachments(session::Session) = Iterators.flatten(attachments(event) for event in session.history)

component(::Type{Assets}, options) = Assets(joinpath(options.directory, "assets"))
componentcategory(::Type{Assets}) = "Interfaces"
componenttitle(::Type{Assets}) = "Attachments"
