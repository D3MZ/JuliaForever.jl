const CODEX_MEDIA_ROOT = "https://chatgpt.com/backend-api"

function codexmedia(url, body, contenttype)
    headers = [bearerheaders(codexcredential())..., "Content-Type" => contenttype,
        "Accept" => "application/json", "originator" => "julia_forever"]
    response = HTTP.post(url; headers, body, retry=false, redirect=false, connect_timeout=10, request_timeout=90)
    jsoninput(String(response.body))
end

struct CodexImages
    directory::String
end

function (images::CodexImages)(request)
    prompt = strip(request.arguments.prompt)
    assets = assetsource(get(request.run.agent.plugins, :assets, nothing))
    generated(assets, images, generateimage(prompt))
end

function generateimage(prompt)
    response = codexmedia("$CODEX_MEDIA_ROOT/codex/images/generations", JSON.json((; prompt)), "application/json")
    base64decode(only(response.data).b64_json)
end

generated(assets::Assets, images, bytes) = store(assets, "generated.png", "image/png", bytes)

function generated(::Nothing, images, bytes)
    mkpath(images.directory; mode=0o700)
    path = joinpath(images.directory, string(uuid4()) * ".png")
    write(path, bytes)
    (; path, mime="image/png")
end

function codextranscribe(audio)
    boundary = string(uuid4())
    body = IOBuffer()
    write(body, "--$boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n", audio, "\r\n--$boundary--\r\n")
    response = codexmedia("$CODEX_MEDIA_ROOT/transcribe", take!(body), "multipart/form-data; boundary=$boundary")
    strip(response.text)
end

codexmediatools() = capabilities(Capability(:image_generation, :generate_image,
    "Generate a PNG using Codex. With Attachments enabled, returns an asset ID for a reply gallery; otherwise returns the PNG path.", Prompt; operation=:generate),)

include("voice.jl")

component(::Type{CodexImages}, options) = CodexImages(joinpath(abspath(options.directory), "images"))
componentname(::Type{CodexImages}) = :image_generation
componenttools(::Type{CodexImages}) = codexmediatools()
componenttitle(::Type{CodexImages}) = "Image generation"
componentdefault(::Type{CodexImages}) = false
