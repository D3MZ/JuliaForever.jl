const WEB_AUDIO_FORMATS = Dict("audio/webm" => "matroska", "audio/mp4" => "mov", "audio/ogg" => "ogg", "audio/wav" => "wav")

function transcode(bytes, format, ffmpeg)
    mktemp() do path, io
        write(io, bytes)
        close(io)
        command = `$ffmpeg -nostdin -v error -protocol_whitelist file,pipe -f $format -i $path -vn -ac 1 -ar $DICTATION_RATE -f s16le pipe:1`
        read(pipeline(command; stderr=devnull))
    end
end

function dictation(action::DraftAction, bytes, format, ffmpeg)
    audio = transcode(bytes, format, ffmpeg)
    webjson(200, (; text=invokelatest(action, wave(audio, DICTATION_RATE))))
end

function respond(interface, ::Val{:POST}, ::Val{:dictation}, request, path)
    action = interface.service(:dictation)
    mime = lowercase(strip(first(split(HTTP.header(request, "Content-Type", ""), ';'))))
    format = WEB_AUDIO_FORMATS[mime]
    fetch(Threads.@spawn dictation(action, convert(Vector{UInt8}, request.body), format, "ffmpeg"))
end

const WS = HTTP.WebSockets

function readaudio(socket)
    message = WS.receive(socket)
    message isa Vector{UInt8} ? message : UInt8[]
end

function webvoice(socket, launcher::SessionLauncher)
    send = voicesender(socket)
    caption = (role, text) -> send((; kind="caption", role, text))
    invokelatest(webvoice, socket, launcher.open, send, caption)
    socket
end

function webvoice(socket, voice, send, caption)
    stopped = Threads.Atomic{Bool}(false)
    timer = Timer(_ -> stopped[] = WS.isclosed(socket), 0.05; interval=0.05)
    try
        voice(() -> readaudio(socket), audio -> WS.send(socket, base64decode(audio.data)),
            caption, () -> send((; kind="ready", rate=LIVE_AUDIO_RATE)), stopped)
    finally
        close(timer)
    end
    socket
end

function webvoice(socket, voice::CodexVoice, send, caption)
    sdp = jsoninput(WS.receive(socket)).sdp
    voice(sdp, answer -> send((; kind="answer", sdp=answer)),
        caption, () -> send((; kind="ready")),
        () -> !WS.isclosed(socket))
    socket
end
