import Tachikoma

const DICTATION_RATE = 16_000
const DICTATION_SECONDS = 60
const SPECTRUM_COLUMNS = 96
const DICTATION_BANDS = reshape(2 .* cospi.(2 .* exp.(range(log(100), log(5800); length=24)) ./ DICTATION_RATE), :, 4)

mutable struct TerminalVoice
    mode::Symbol
    session::Symbol
    started::UInt64
    stop::Threads.Atomic{Bool}
    send::Threads.Atomic{Bool}
    listening::Bool
    spectrum::Vector{NTuple{4,Bool}}
    canvas::Tachikoma.Canvas
    caption::String
end
TerminalVoice(mode, session) = TerminalVoice(mode, session, time_ns(), Threads.Atomic{Bool}(false), Threads.Atomic{Bool}(false),
    false, sizehint!(NTuple{4,Bool}[], SPECTRUM_COLUMNS), Tachikoma.Canvas(cld(SPECTRUM_COLUMNS, 2), 1), "")

terminalplugins(callback) = (;)
voiceplugin(::Val{:dictate}) = :dictation
voiceplugin(::Val{:voice}) = :live_voice
voiceunavailable(::Val{:dictate}) = "Dictation needs Codex media: the Codex CLI on PATH, `codex login`, and Codex media enabled."
voiceunavailable(::Val{:voice}) = "Live voice needs OPENAI_API_KEY with Realtime access. Set it before launching jf."
voicekeys(bindings, plugins) = merge(bindings,
    Dict{Tuple{Symbol,Char},Symbol}(key => action for (key, action, role) in (((:ctrl, 'g'), :dictate, :dictation), ((:ctrl, 't'), :voice, :live_voice))
        if haskey(plugins, role) && !haskey(bindings, key)))

function microphone(rate)
    ffmpeg = Sys.which("ffmpeg")
    ffmpeg === nothing && throw(CodexError("Install FFmpeg to use the microphone."))
    format = Sys.isapple() ? "avfoundation" : Sys.islinux() ? "pulse" : throw(CodexError("Microphone capture is supported on macOS and Linux."))
    device = Sys.isapple() ? ":default" : "default"
    open(pipeline(ignorestatus(`$ffmpeg -nostdin -v error -f $format -i $device -ac 1 -ar $rate -f s16le pipe:1`); stderr=devnull), "r")
end

function wave(audio)
    bytes = UInt32(length(audio))
    rate = UInt32(DICTATION_RATE)
    io = IOBuffer()
    write(io, "RIFF", htol(bytes + UInt32(36)), "WAVEfmt ", htol(UInt32(16)), htol(UInt16(1)), htol(UInt16(1)),
        htol(rate), htol(rate * UInt32(2)), htol(UInt16(2)), htol(UInt16(16)), "data", htol(bytes), audio)
    take!(io)
end

function audible(samples, coefficient)
    previous = before = 0.0
    for sample in samples
        next = ltoh(sample) / 32768 + coefficient * previous - before
        before, previous = previous, next
    end
    sqrt(max(0, previous^2 + before^2 - coefficient * previous * before)) / length(samples) >= 0.005
end

function voicecapture(f, voice, rate)
    process = microphone(rate)
    timer = Timer(_ -> voice.stop[] && killprocess(process), 0.05; interval=0.05)
    try
        f(process)
    finally
        close(timer)
        killprocess(process)
        close(process)
    end
end

function recorddictation(voice, plugin, update)
    audio = voicecapture(voice, DICTATION_RATE) do mic
        io = IOBuffer()
        update(:listening, true)
        while !voice.stop[] && position(io) < 2 * DICTATION_RATE * DICTATION_SECONDS
            chunk = read(mic, 1280)
            resize!(chunk, length(chunk) & ~1)
            isempty(chunk) && break
            write(io, chunk)
            samples = reinterpret(Int16, chunk)
            update(:spectrum, ntuple(band -> any(coefficient -> audible(samples, coefficient), view(DICTATION_BANDS, :, band)), 4))
        end
        take!(io)
    end
    voice.stop[] && !voice.send[] && return nothing
    isempty(audio) && throw(CodexError("No audio recorded. Check your microphone permissions."))
    voice.send[] || throw(CodexError("Dictation stopped. Press Ctrl+G to record again (60-second limit)."))
    plugin(wave(audio))
end

function recordlivevoice(voice, plugin, update)
    ffplay = Sys.which("ffplay")
    ffplay === nothing && throw(CodexError("Install FFplay (part of FFmpeg) to hear live voice."))
    speaker = mic = nothing
    try
        ready = () -> begin
            voice.stop[] && return
            speaker = open(pipeline(ignorestatus(`$ffplay -loglevel error -nodisp -autoexit -analyzeduration 0 -probesize 32 -f s16le -ar $LIVE_AUDIO_RATE -ch_layout mono -i pipe:0`); stdout=devnull, stderr=devnull), "w")
            mic = microphone(LIVE_AUDIO_RATE)
            update(:listening, true)
        end
        readaudio = () -> begin
            mic === nothing && return UInt8[]
            audio = read(mic, 1920)
            isempty(audio) && !voice.stop[] && throw(CodexError("Microphone stopped. Check your microphone permissions."))
            resize!(audio, length(audio) & ~1)
        end
        play = audio -> begin
            audio.sampleRate == LIVE_AUDIO_RATE && audio.numChannels == 1 || throw(CodexError("OpenAI sent an unsupported live audio format."))
            speaker === nothing || write(speaker, base64decode(audio.data))
        end
        plugin(readaudio, play, (role, text) -> update(:caption, "$role: $text"), ready, voice.stop)
    finally
        for process in (mic, speaker)
            process === nothing && continue
            killprocess(process)
            close(process)
        end
    end
    nothing
end

function startvoice!(model, mode)
    action = Val(mode)
    plugin = get(terminalplugins(model.submit), voiceplugin(action), nothing)
    if plugin === nothing || plugin isa DisabledCapability
        return attach!(model, voiceunavailable(action))
    end
    voice = model.voice = TerminalVoice(mode, model.selected)
    Threads.@spawn begin
        update = (kind, value) -> (!voice.stop[] || kind ∈ (:done, :error)) ? queue!(model, Notice(voice.session, :voice, :terminal_voice, (voice, kind, value))) : nothing
        try
            text = (mode === :voice ? recordlivevoice : recorddictation)(voice, plugin, update)
            update(:done, text)
        catch error
            error isa InterruptException && rethrow()
            update(:error, error isa CodexError ? error.message : "Voice session could not finish.")
        end
    end
    nothing
end

function stopvoice!(model; send=false)
    voice = model.voice
    voice === nothing && return
    voice.send[] = send
    voice.stop[] = true
    send || (model.voice = nothing)
end

function acceptvoice!(model, notice)
    voice, kind, value = notice.value
    model.voice === voice || return
    if kind === :listening
        voice.listening = true
    elseif kind === :spectrum
        length(voice.spectrum) >= SPECTRUM_COLUMNS && popfirst!(voice.spectrum)
        push!(voice.spectrum, value)
    elseif kind === :caption
        voice.caption = value
    else
        model.voice = nothing
        if kind === :error
            attach!(model, value)
        elseif voice.mode === :dictate
            if value === nothing || isempty(strip(value))
                attach!(model, "No speech recognized.")
            else
                submitdictated!(model, value)
            end
        else
            attach!(model, "Live voice ended.")
        end
    end
end

function voicekey!(model, action)
    voice = model.voice
    voice === nothing && return false
    if action ∈ (:cancel, :clear) || (voice.mode === :voice && action === :voice)
        stopvoice!(model)
        attach!(model, voice.mode === :voice ? "Live voice stopped." : "Dictation canceled.")
    elseif action === :submit && voice.mode === :dictate && voice.listening && !voice.stop[]
        stopvoice!(model; send=true)
    end
    true
end

function voicelabel(voice, elapsed)
    minutes, seconds = divrem(elapsed ÷ 1_000_000_000, 60)
    clock = string(minutes, ':', lpad(seconds, 2, '0'))
    frames = Tachikoma.SPINNER_BRAILLE
    tick = Tachikoma.animations_enabled() ? elapsed ÷ 100_000_000 : 0
    spinner = frames[mod(tick, length(frames)) + 1]
    voice.stop[] ? "$spinner Transcribing…" : voice.mode === :voice ?
        (voice.listening ? "● Live voice $clock" : "$spinner Connecting to OpenAI…") :
        (voice.listening ? "● Recording $clock" : "$spinner Opening microphone…")
end

function drawspectrum!(voice, buffer, area, style)
    canvas, spectrum = voice.canvas, voice.spectrum
    firstcolumn = max(1, length(spectrum) - 2area.width + 1)
    Tachikoma.clear!(canvas)
    canvas.style = style
    for (i, column) in enumerate(@view spectrum[firstcolumn:end]), (band, on) in enumerate(column)
        on && Tachikoma.set_point!(canvas, i - 1, 4 - band)
    end
    Tachikoma.render(canvas, area, buffer)
    nothing
end

function drawvoice!(voice, buffer, area, themed)
    style = themed ? Tachikoma.tstyle(:accent) : Tachikoma.Style(fg=Tachikoma.ColorRGB(231, 154, 243))
    label = voicelabel(voice, time_ns() - voice.started)
    x = Tachikoma.set_string!(buffer, area.x, area.y, label, style, area) + 2
    content = Tachikoma.margin(area; left=x - area.x)
    hint = voice.mode === :dictate && !voice.stop[] ? "Enter sends · Esc cancels" : "Esc stops"
    columns = textwidth(hint)
    if columns < content.width
        slot = Tachikoma.anchor(content, columns, 1; h=:right)
        Tachikoma.set_string!(buffer, slot.x, slot.y, hint, Tachikoma.tstyle(:text_dim), slot)
        content = Tachikoma.margin(content; right=columns + 1)
    end
    if voice.mode === :voice
        Tachikoma.set_string!(buffer, content.x, content.y, terminaltext(voice.caption), Tachikoma.tstyle(:text_dim), content)
    elseif !voice.stop[]
        drawspectrum!(voice, buffer, content, jfstyle(:user, themed))
    end
    nothing
end
