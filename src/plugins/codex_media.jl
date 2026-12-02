using UUIDs: uuid4
using Base64: base64decode

const CODEX_MEDIA_ROOT = "https://chatgpt.com/backend-api"
const LIVE_AUDIO_RATE = 24_000

function codexmedia(url, body, contenttype)
    function send(token)
        headers = ["Authorization" => "Bearer $token", "Content-Type" => contenttype,
            "Accept" => "application/json", "originator" => "julia_forever"]
        HTTP.post(url; headers, body, retry=false, redirect=false, status_exception=false,
            connect_timeout=10, request_timeout=90)
    end
    try
        response = send(codexcredential())
        response.status == 401 && (response = send(codexcredential(; refreshToken=true)))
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

codexmediaplugins(directory) = (; image_generation=CodexImages(joinpath(abspath(directory), "images")), dictation=codextranscribe, live_voice=codexlivevoice)

function codexlivevoice(readaudio, play, caption, ready, stopped; connect=HTTP.WebSockets.open)
    # Codex app-server reports that realtime requires API-key auth. Use the
    # supported OpenAI Realtime endpoint without touching Codex's stored login.
    token = get(ENV, "OPENAI_API_KEY", "")
    isempty(token) && throw(CodexError("Live voice requires OPENAI_API_KEY. Codex sign-in is used for images and dictation."))
    model = get(ENV, "JULIAFOREVER_REALTIME_MODEL", "gpt-realtime-2.1")
    url = "wss://api.openai.com/v1/realtime"
    try
        connect(url; query=(; model), headers=["Authorization" => "Bearer $token"], redirect=false,
            connect_timeout=10, response_header_timeout=15, write_idle_timeout=10, suppress_close_error=true) do socket
            realtimevoice(socket, readaudio, play, caption, ready, stopped)
        end
    catch error
        error isa InterruptException && rethrow()
        stopped[] && return
        error isa CodexError && rethrow()
        throw(CodexError("Could not connect to OpenAI live voice. Check OPENAI_API_KEY and Realtime access."))
    end
end

function realtimevoice(socket, readaudio, play, caption, ready, stopped)
    send(packet) = HTTP.WebSockets.send(socket, JSON.json(packet))
    format = (type="audio/pcm", rate=LIVE_AUDIO_RATE)
    audio = (input=(; format, transcription=(model="gpt-4o-mini-transcribe",), turn_detection=(type="server_vad",)),
        output=(; format, voice="marin"))
    timer = Timer(_ -> stopped[] && close(socket), 0.05; interval=0.05)
    sender = nothing
    failure = Ref{Union{Nothing,CodexError}}(nothing)
    try
        send((type="session.update", session=(type="realtime", instructions="You are Julia Forever. Keep spoken replies concise.", output_modalities=("audio",), audio)))
        for message in socket
            stopped[] && break
            event = jsoninput(message)
            kind = event.type
            if kind == "session.updated" && sender === nothing
                ready()
                sender = @async try
                    while !stopped[]
                        data = readaudio()
                        isempty(data) && break
                        send((type="input_audio_buffer.append", audio=base64encode(data)))
                    end
                catch error
                    stopped[] || (failure[] = error isa CodexError ? error : CodexError("Live voice audio could not be sent."))
                finally
                    stopped[] || close(socket)
                end
            elseif kind == "response.output_audio.delta"
                play((data=event.delta, sampleRate=LIVE_AUDIO_RATE, numChannels=1))
            elseif kind == "conversation.item.input_audio_transcription.completed"
                caption("You", event.transcript)
            elseif kind == "response.output_audio_transcript.done"
                caption("Julia", event.transcript)
            elseif kind == "error"
                throw(CodexError("OpenAI rejected a live voice request. Check that your Realtime model supports audio."))
            end
        end
    finally
        close(timer)
    end
    failure[] === nothing || throw(failure[])
end
