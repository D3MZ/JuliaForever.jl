const CODEX_MEDIA_ROOT = "https://chatgpt.com/backend-api"

function codexauthorized(send; credential=codexcredential)
    token = credential(; refreshToken=false)
    response = send(token)
    if response.status == 401
        token = credential(; refreshToken=true)
        response = send(token)
    end
    (; response, token)
end

function codexmedia(url, body, contenttype)
    function send(token)
        headers = [bearerheaders(token)..., "Content-Type" => contenttype,
            "Accept" => "application/json", "originator" => "julia_forever"]
        HTTP.post(url; headers, body, retry=false, redirect=false, status_exception=false,
            connect_timeout=10, request_timeout=90)
    end
    try
        response = codexauthorized(send).response
        response.status in (401, 403) && throw(CodexError("Codex media authorization failed. Check `codex login status`."))
        response.status == 200 || throw(CodexError("Codex media returned HTTP $(response.status). Retry the request."))
        jsoninput(String(response.body))
    catch error
        error isa Union{CodexError,InterruptException} && rethrow()
        throw(CodexError("Codex media request failed."))
    end
end

struct CodexImages
    directory::String
end

function (images::CodexImages)(request)
    prompt = strip(request.arguments.prompt)
    assets = assetsource(get(request.run.agent.plugins, :assets, nothing))
    isempty(prompt) ? (; error="Enter an image prompt.") : generated(assets, images, generateimage(prompt))
end

function generateimage(prompt)
    response = codexmedia("$CODEX_MEDIA_ROOT/codex/images/generations", JSON.json((; prompt)), "application/json")
    bytes = base64decode(only(response.data).b64_json)
    imagemime(bytes) == "image/png" || throw(CodexError("Codex returned an invalid PNG."))
    bytes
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

codexmediatools() = (generate_image=Capability(:image_generation, :generate_image,
    "Generate a PNG using Codex. With Attachments enabled, returns an asset ID for a reply gallery; otherwise returns the PNG path.", Prompt; operation=:generate),)

include("voice.jl")

component(::Type{CodexImages}, options) = CodexImages(joinpath(abspath(options.directory), "images"))
componentname(::Type{CodexImages}) = :image_generation
componenttools(::Type{CodexImages}) = codexmediatools()
componenttitle(::Type{CodexImages}) = "Image generation"
componentdefault(::Type{CodexImages}) = false
