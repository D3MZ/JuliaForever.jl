const DICTATION_COLUMNS = 96

mutable struct TerminalVoice
    mode::Symbol
    session::Symbol
    started::UInt64
    stop::Threads.Atomic{Bool}
    send::Threads.Atomic{Bool}
    listening::Bool
    levels::Vector{UInt8}
    caption::String
end
TerminalVoice(mode, session) = TerminalVoice(mode, session, time_ns(), Threads.Atomic{Bool}(false), Threads.Atomic{Bool}(false),
    false, sizehint!(UInt8[], DICTATION_COLUMNS), "")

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
    format, device = if Sys.isapple()
        "avfoundation", ":default"
    elseif Sys.islinux()
        "pulse", "default"
    else
        throw(CodexError("Microphone capture is supported on macOS and Linux."))
    end
    open(pipeline(ignorestatus(`$ffmpeg -nostdin -v error -f $format -i $device -ac 1 -ar $rate -f s16le pipe:1`); stderr=devnull), "r")
end

function dictationlevel(samples)
    power = sum(abs2 ∘ Int64 ∘ ltoh, samples) / (length(samples) * abs2(Int64(typemin(Int16))))

    round(UInt8, clamp((10log10(power) + 60) / 6, 0, length(BARS_V)))
end

function voicecapture(f, voice, process)
    timer = Timer(_ -> voice.stop[] && killprocess(process), 0.05; interval=0.05)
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
    while !voice.stop[] && !eof(mic)
        chunk = read(mic, 1280)
        resize!(chunk, length(chunk) & ~1)
        isempty(chunk) && break
        iszero(position(io)) && update(:listening, true)
        write(io, chunk)
        update(:level, dictationlevel(reinterpret(Int16, chunk)))
    end
    take!(io)
end

function recorddictation(voice, plugin, update)
    audio = voicecapture(voice, microphone(DICTATION_RATE)) do mic
        capture(mic, voice, update)
    end
    if isempty(audio) && (voice.send[] || !voice.stop[])
        update(:error, "No audio recorded. Check your microphone permissions.")
    elseif voice.send[]
        update(:done, plugin(wave(audio, DICTATION_RATE)))
    elseif !voice.stop[]
        update(:error, "Microphone capture stopped before dictation was submitted.")
    end
    voice
end

readaudio(::Nothing, voice) = UInt8[]
function readaudio(mic, voice)
    audio = read(mic, 1920)
    isempty(audio) && !voice.stop[] && throw(CodexError("Microphone stopped. Check your microphone permissions."))
    resize!(audio, length(audio) & ~1)
end

voicecaption(update) = (role, text) -> update(:caption, "$role: $text")

function recordlivevoice(voice, plugin, update)
    ffplay = Sys.which("ffplay")
    ffplay === nothing && throw(CodexError("Install FFplay (part of FFmpeg) to hear live voice."))
    speaker = mic = nothing
    try
        ready = () -> begin
            if !voice.stop[]
                speaker = open(pipeline(ignorestatus(`$ffplay -loglevel error -nodisp -autoexit -analyzeduration 0 -probesize 32 -f s16le -ar $LIVE_AUDIO_RATE -ch_layout mono -i pipe:0`); stdout=devnull, stderr=devnull), "w")
                mic = microphone(LIVE_AUDIO_RATE)
                update(:listening, true)
            end
            voice
        end
        play = audio -> begin
            audio.sampleRate == LIVE_AUDIO_RATE && audio.numChannels == 1 || throw(CodexError("OpenAI sent an unsupported live audio format."))
            speaker === nothing || write(speaker, base64decode(audio.data))
        end
        plugin(() -> readaudio(mic, voice), play, voicecaption(update), ready, voice.stop)
    finally
        for process in (mic, speaker)
            process === nothing && continue
            killprocess(process)
            close(process)
        end
    end
    voice
end

include("codexvoice.jl")

function startvoice!(model, mode)
    action = Val(mode)
    plugin = get(terminalplugins(model.submit), voiceplugin(action), nothing)
    if plugin === nothing
        attach!(model, voiceunavailable(action))
    else
        startvoice!(model, mode, plugin)
    end
    model
end

function startvoice!(model, mode, plugin)
    voice = model.voice = TerminalVoice(mode, model.selected)
    Threads.@spawn begin
        update = (kind, value) -> (!voice.stop[] || kind ∈ (:done, :error)) ? queue!(model, Notice(voice.session, :voice, :terminal_voice, (voice, kind, value))) : voice
        try
            record!(model, voice, plugin, update, Val(mode))
        catch error
            error isa InterruptException && rethrow()
            update(:error, voicemessage(error, "Voice session could not finish."))
        end
    end
    voice
end

record!(model, voice, plugin, update, ::Val{:dictate}) = recorddictation(voice, plugin, update)
function record!(model, voice, plugin, update, ::Val{:voice})
    generation = model.display.generation[]
    withvoice(agenthost(model.submit), voice.session, "terminal", agent -> terminalagent(agent, model, generation)) do
        update(:done, recordlivevoice(voice, plugin, update))
    end
end

stopvoice!(model; send=false) = stopvoice!(model, model.voice, send)
stopvoice!(model, ::Nothing, send) = model
function stopvoice!(model, voice, send)
    voice.send[] = send
    voice.stop[] = true
    send || (model.voice = nothing)
    model
end

function acceptvoice!(model, notice)
    voice, kind, value = notice.value
    model.voice === voice && acceptvoice!(model, voice, Val(kind), value)
    model
end

acceptvoice!(model, voice, ::Val{:listening}, value) = voice.listening = true
acceptvoice!(model, voice, ::Val{:caption}, value) = voice.caption = value
function acceptvoice!(model, voice, ::Val{:level}, value)
    length(voice.levels) == DICTATION_COLUMNS && popfirst!(voice.levels)
    push!(voice.levels, value)
end

function acceptvoice!(model, voice, kind, value)
    model.voice = nothing
    if kind isa Val{:error}
        attach!(model, value)
    elseif voice.mode === :dictate
        value === nothing || isempty(strip(value)) ? attach!(model, "No speech recognized.") : insertdictation!(model.input, value)
    else
        attach!(model, "Live voice ended.")
    end
    model
end

voicekey!(model, action) = (isempty(model.requests.banner) || action === :voice || action === :cancel) && voicekey!(model, model.voice, action)
voicekey!(model, ::Nothing, action) = false
function voicekey!(model, voice, action)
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
    frames = SPINNER_BRAILLE
    tick = animations_enabled() ? elapsed ÷ 100_000_000 : 0
    spinner = frames[mod(tick, length(frames)) + 1]
    voice.stop[] ? "$spinner Transcribing…" : voice.mode === :voice ?
        (voice.listening ? "● Live voice $clock" : "$spinner Connecting…") :
        (voice.listening ? "● Recording $clock" : "$spinner Opening microphone…")
end

function drawenvelope!(levels, buffer, area, style, muted)
    width = min(DICTATION_COLUMNS, area.width)
    offset = length(levels) - width
    bars = map(glyph -> Cell(glyph, style), BARS_V)
    baseline = Cell(first(BARS_V), muted)

    for column in 1:width
        level = get(levels, offset + column, 0x00)
        set!(buffer, area.x + column - 1, area.y, iszero(level) ? baseline : bars[level])
    end
    buffer
end

function drawvoice!(voice, buffer, area)
    Tachikoma.area(area) > 0 && drawvoicecontent!(voice, buffer, area)
    buffer
end

function drawvoicecontent!(voice, buffer, area)
    style = tstyle(:accent)
    muted = tstyle(:text_dim)
    label = voicelabel(voice, time_ns() - voice.started)
    x = set_string!(buffer, area.x, area.y, label, style, area) + 2
    content = margin(area; left=x - area.x)
    recording, hint = if voice.mode === :dictate && !voice.stop[]
        voice.listening ? (true, "Enter transcribes · Esc cancels") : (false, "Esc cancels")
    else
        false, "Esc stops"
    end
    columns = textwidth(hint)
    if columns < content.width && (!recording || 2columns <= content.width)
        slot = anchor(content, columns, 1; h=:right)
        set_string!(buffer, slot.x, slot.y, hint, muted, slot)
        content = margin(content; right=columns + 1)
    end
    if voice.mode === :voice
        set_string!(buffer, content.x, content.y, sanitize(voice.caption), muted, content)
    elseif recording
        drawenvelope!(voice.levels, buffer, content, tstyle(:primary), muted)
    end
    buffer
end
