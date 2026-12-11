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
    try
        audio = transcode(bytes, format, ffmpeg)
        isempty(audio) ? failure(422, "No audio was recorded.") : webjson(200, (; text=invokelatest(action, wave(audio, DICTATION_RATE))))
    catch error
        error isa InterruptException && rethrow()
        failure(422, voicemessage(error, "Could not transcribe this recording."))
    end
end

function respond(interface, ::Val{:POST}, ::Val{:dictation}, request, path)
    action = interface.service(:dictation)
    mime = lowercase(strip(first(split(HTTP.header(request, "Content-Type", ""), ';'))))
    format = get(WEB_AUDIO_FORMATS, mime, "")
    ffmpeg = Sys.which("ffmpeg")
    if !(action isa DraftAction)
        webmissing()
    elseif isempty(format)
        failure(415, "This recording format is not supported.")
    elseif ffmpeg === nothing
        failure(503, "Install FFmpeg on the Julia host to use browser dictation.")
    else
        fetch(Threads.@spawn dictation(action, convert(Vector{UInt8}, request.body), format, ffmpeg))
    end
end

const WS = HTTP.WebSockets

function readaudio(socket)
    message = WS.receive(socket)
    message isa Vector{UInt8} ? message : UInt8[]
end

function webvoice(socket, launcher::SessionLauncher)
    send(value) = WS.send(socket, JSON.json(value))
    try
        invokelatest(webvoice, socket, launcher.open, send)
    catch error
        error isa InterruptException && rethrow()
        WS.isclosed(socket) || send((; kind="error", text=voicemessage(error, "Live voice connection ended.")))
    end
    socket
end

function webvoice(socket, voice, send)
    stopped = Threads.Atomic{Bool}(false)
    timer = Timer(_ -> stopped[] = WS.isclosed(socket), 0.05; interval=0.05)
    try
        voice(() -> readaudio(socket), audio -> WS.send(socket, base64decode(audio.data)),
            (role, text) -> send((; kind="caption", role, text)),
            () -> send((; kind="ready", rate=LIVE_AUDIO_RATE)), stopped)
    finally
        close(timer)
    end
    socket
end

function webvoice(socket, voice::CodexVoice, send)
    timedwait(() -> WS.isready(socket) || WS.isclosed(socket), 10) === :ok ||
        throw(CodexError("Live voice did not receive a microphone offer."))
    if !WS.isclosed(socket)
        message = WS.receive(socket)
        message isa String || throw(CodexError("Invalid live voice offer."))
        sdp = get(jsoninput(message), :sdp, "")
        voice(sdp, answer -> send((; kind="answer", sdp=answer)),
            (role, text) -> send((; kind="caption", role, text)), () -> send((; kind="ready")),
            () -> !WS.isclosed(socket))
    end
    socket
end
