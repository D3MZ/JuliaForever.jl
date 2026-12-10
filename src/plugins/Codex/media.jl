using UUIDs: uuid4
using Base64: base64decode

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
        headers = ["Authorization" => "Bearer $token", "Content-Type" => contenttype,
            "Accept" => "application/json", "originator" => "julia_forever"]
        HTTP.post(url; headers, body, retry=false, redirect=false, status_exception=false,
            connect_timeout=10, request_timeout=90)
    end
    try
        response = codexauthorized(send).response
        response.status in (401, 403) && throw(CodexError("Codex did not authorize media access. Check `codex login status`."))
        response.status == 200 || throw(CodexError("Codex media returned HTTP $(response.status). Retry the request."))
        jsoninput(String(response.body))
    catch error
        error isa Union{CodexError,InterruptException} && rethrow()
        throw(CodexError("Could not complete the Codex media request."))
    end
end

struct CodexImages
    directory::String
end

function (images::CodexImages)(request)
    prompt = strip(request.arguments.prompt)
    isempty(prompt) && return (; error="Enter an image prompt.")
    response = codexmedia("$CODEX_MEDIA_ROOT/codex/images/generations", JSON.json((; prompt)), "application/json")
    bytes = base64decode(only(response.data).b64_json)
    length(bytes) >= 8 && bytes[1:8] == UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] || throw(CodexError("Codex did not return a PNG image."))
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

codexmediatools() = (generate_image=ToolSpec(:generate_image,
    "Generate a PNG from a text prompt using Codex. Return the generated file path to the user. Do not substitute a drawing or an SVG.",
    parameters((prompt=STRINGPROPERTY,)), arguments -> Invocation{:image_generation}(:generate, arguments)),)

include("voice.jl")

builtin!(:image_generation, options -> CodexImages(joinpath(abspath(options.directory), "images")); name="Image generation", description="Generate a PNG using the Codex sign-in.", category="Tools", isdefault=false, tools=codexmediatools())

builtin!(:dictation, _ -> DraftAction("Dictate", codextranscribe); name="Dictation", description="Transcribe speech into an editable draft.", category="Interfaces", isdefault=false)
