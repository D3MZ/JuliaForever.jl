using UUIDs: UUID, uuid4
using Base64: base64encode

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
const ASSET_SOURCE = Base.ScopedValues.ScopedValue{Union{Nothing,Assets}}(nothing)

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

function signature(bytes, prefix, offset=0)
    length(bytes) >= offset + length(prefix) && all(i -> bytes[offset + i] == prefix[i], eachindex(prefix))
end

function imagemime(bytes)
    if signature(bytes, (0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))
        "image/png"
    elseif signature(bytes, (0xff, 0xd8, 0xff))
        "image/jpeg"
    elseif signature(bytes, codeunits("RIFF")) && signature(bytes, codeunits("WEBP"), 8)
        "image/webp"
    elseif signature(bytes, codeunits("GIF87a")) || signature(bytes, codeunits("GIF89a"))
        "image/gif"
    elseif length(bytes) >= 26 && signature(bytes, codeunits("BM")) && bytes[15] in (12, 40, 52, 56, 64, 108, 124) && iszero(bytes[16] | bytes[17] | bytes[18])
        "image/bmp"
    end
end

function assetmime(bytes)
    mime = imagemime(bytes)
    if mime !== nothing
        mime
    elseif signature(bytes, codeunits("%PDF-"))
        "application/pdf"
    elseif isvalid(String, bytes) && !any(==(0x00), bytes)
        "text/plain"
    else
        "application/octet-stream"
    end
end

isimage(asset::Asset) = asset.mime in ("image/png", "image/jpeg", "image/webp", "image/gif")
store(assets, name, bytes) = store(assets, name, assetmime(bytes), bytes)

attachments(event) = ()
attachments(event::UserMessage{AttachedMessage}) = event.content.files
attachments(session::Session) = Iterators.flatten(attachments(event) for event in session.history)

builtin!(:assets, options -> Assets(joinpath(options.directory, "assets")); name="Attachments", description="Store sent files and workspace media as session assets.", category="Interfaces")
