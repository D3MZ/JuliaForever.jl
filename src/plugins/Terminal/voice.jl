const DICTATION_COLUMNS = 96

mutable struct TerminalVoice
    mode::Symbol
    session::Symbol
    started::UInt64
    stop::Channel{Bool}
    listening::Bool
    levels::Vector{UInt8}
    caption::String
end
TerminalVoice(mode, session) = TerminalVoice(mode, session, time_ns(), Channel{Bool}(1),
    false, sizehint!(UInt8[], DICTATION_COLUMNS), "")
voicesend(voice) = !isopen(voice.stop) && fetch(voice.stop)

terminalplugins(callback) = (;)
voiceplugin(::Val{:dictate}) = :dictation
voiceplugin(::Val{:voice}) = :live_voice
voiceunavailable(::Val{:dictate}) = "Dictation needs Codex media: the Codex CLI on PATH, `codex login`, and Codex media enabled."
voiceunavailable(::Val{:voice}) = "Enable Codex media and sign in with ChatGPT through `codex login` to use live voice."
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

function dictationlevel(samples)
    power = sum(abs2 ∘ Int64 ∘ ltoh, samples) / (length(samples) * abs2(Int64(typemin(Int16))))
    # Give speech room to vary in one row: about 6 dB per glyph step from −60 dBFS.
    round(UInt8, clamp((10log10(power) + 60) / 6, 0, length(Tachikoma.BARS_V)))
end

function voicecapture(f, voice, rate)
    process = microphone(rate)
    timer = Timer(_ -> !isopen(voice.stop) && killprocess(process), 0.05; interval=0.05)
    try
        f(process)
    finally
        close(timer)
        killprocess(process)
        close(process)
    end
end

function capture(mic, voice, update)
    io = IOBuffer()
    while isopen(voice.stop) && !eof(mic)
        chunk = read(mic, 1280) # 40 ms of mono s16le at DICTATION_RATE
        resize!(chunk, length(chunk) & ~1)
        isempty(chunk) && break
        iszero(position(io)) && update(:listening, true)
        write(io, chunk)
        update(:level, dictationlevel(reinterpret(Int16, chunk)))
    end
    take!(io)
end

function recorddictation(voice, plugin, update)
    audio = voicecapture(voice, DICTATION_RATE) do mic
        capture(mic, voice, update)
    end
    if isempty(audio) && (voicesend(voice) || isopen(voice.stop))
        update(:error, "No audio recorded. Check your microphone permissions.")
    elseif voicesend(voice)
        update(:done, plugin(wave(audio, DICTATION_RATE)))
    elseif isopen(voice.stop)
        update(:error, "Microphone capture stopped before dictation was submitted.")
    end
    nothing
end

function recordlivevoice(voice, plugin, update)
    ffplay = Sys.which("ffplay")
    ffplay === nothing && throw(CodexError("Install FFplay (part of FFmpeg) to hear live voice."))
    speaker = mic = nothing
    try
        ready = () -> begin
            !isopen(voice.stop) && return
            speaker = open(pipeline(ignorestatus(`$ffplay -loglevel error -nodisp -autoexit -analyzeduration 0 -probesize 32 -f s16le -ar $LIVE_AUDIO_RATE -ch_layout mono -i pipe:0`); stdout=devnull, stderr=devnull), "w")
            mic = microphone(LIVE_AUDIO_RATE)
            update(:listening, true)
        end
        readaudio = () -> begin
            mic === nothing && return UInt8[]
            audio = read(mic, 1920)
            isempty(audio) && isopen(voice.stop) && throw(CodexError("Microphone stopped. Check your microphone permissions."))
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

include("codexvoice.jl")

function startvoice!(model, mode)
    action = Val(mode)
    plugin = get(terminalplugins(model.submit), voiceplugin(action), nothing)
    if plugin === nothing || plugin isa DisabledCapability
        return attach!(model, voiceunavailable(action))
    end
    voice = model.voice = TerminalVoice(mode, model.selected)
    Threads.@spawn begin
        update = (kind, value) -> (isopen(voice.stop) || kind ∈ (:done, :error)) ? queue!(model, Notice(voice.session, :voice, :terminal_voice, (voice, kind, value))) : nothing
        try
            mode === :voice ? update(:done, recordlivevoice(voice, plugin, update)) : recorddictation(voice, plugin, update)
        catch error
            error isa InterruptException && rethrow()
            update(:error, voicemessage(error, "Voice session could not finish."))
        end
    end
    nothing
end

function stopvoice!(model; send=false)
    voice = model.voice
    voice === nothing && return
    isopen(voice.stop) && (put!(voice.stop, send); close(voice.stop))
    send || (model.voice = nothing)
end

function acceptvoice!(model, notice)
    voice, kind, value = notice.value
    model.voice === voice || return
    if kind === :listening
        voice.listening = true
    elseif kind === :level
        length(voice.levels) == DICTATION_COLUMNS && popfirst!(voice.levels)
        push!(voice.levels, value)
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
                insertdictation!(model.input, value)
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
    elseif action === :submit && voice.mode === :dictate && voice.listening && isopen(voice.stop)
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
    !isopen(voice.stop) ? "$spinner Transcribing…" : voice.mode === :voice ?
        (voice.listening ? "● Live voice $clock" : "$spinner Connecting…") :
        (voice.listening ? "● Recording $clock" : "$spinner Opening microphone…")
end

function drawenvelope!(levels, buffer, area, style, muted)
    width = min(DICTATION_COLUMNS, area.width)
    offset = length(levels) - width
    bars = map(glyph -> Tachikoma.Cell(glyph, style), Tachikoma.BARS_V)
    baseline = Tachikoma.Cell(first(Tachikoma.BARS_V), muted)
    # These single-width glyphs go in the untouched plot slot.
    for column in 1:width
        level = get(levels, offset + column, 0x00)
        Tachikoma.set!(buffer, area.x + column - 1, area.y, iszero(level) ? baseline : bars[level])
    end
    nothing
end

function drawvoice!(voice, buffer, area)
    Tachikoma.area(area) > 0 || return
    style = Tachikoma.tstyle(:accent)
    muted = Tachikoma.tstyle(:text_dim)
    label = voicelabel(voice, time_ns() - voice.started)
    x = Tachikoma.set_string!(buffer, area.x, area.y, label, style, area) + 2
    content = Tachikoma.margin(area; left=x - area.x)
    recording = voice.mode === :dictate && voice.listening && isopen(voice.stop)
    hint = voice.mode === :dictate && isopen(voice.stop) ? (recording ? "Enter transcribes · Esc cancels" : "Esc cancels") : "Esc stops"
    columns = textwidth(hint)
    if columns < content.width && (!recording || 2columns <= content.width)
        slot = Tachikoma.anchor(content, columns, 1; h=:right)
        Tachikoma.set_string!(buffer, slot.x, slot.y, hint, muted, slot)
        content = Tachikoma.margin(content; right=columns + 1)
    end
    if voice.mode === :voice
        Tachikoma.set_string!(buffer, content.x, content.y, terminaltext(voice.caption), muted, content)
    elseif recording
        drawenvelope!(voice.levels, buffer, content, Tachikoma.tstyle(:primary), muted)
    end
    nothing
end
