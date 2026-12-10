const LIVE_AUDIO_RATE = 24_000

struct VoiceError <: Exception
    message::String
end

Base.showerror(io::IO, error::VoiceError) = print(io, error.message)
voicemessage(error, fallback) = fallback
voicemessage(error::Union{CodexError,VoiceError}, fallback) = error.message

struct LiveVoice
    token::String
    model::String
    speaker::String
    transcription::String
    instructions::String
end

function LiveVoice(env)
    LiveVoice(env["OPENAI_API_KEY"], get(env, "JULIAFOREVER_REALTIME_MODEL", "gpt-realtime-2.1"),
        get(env, "JULIAFOREVER_REALTIME_VOICE", "marin"), get(env, "JULIAFOREVER_REALTIME_TRANSCRIPTION", "gpt-4o-mini-transcribe"),
        get(env, "JULIAFOREVER_REALTIME_INSTRUCTIONS", "You are Julia Forever. Keep spoken replies concise."))
end

(voice::LiveVoice)(arguments...) = livevoice(voice, arguments...)
include("realtime.jl")

voicebackend(::Val{true}, env) = CodexVoice(env)
voicebackend(::Val{false}, env) = LiveVoice(env)

builtin!(:live_voice, options -> SessionLauncher("Live voice", voicebackend(Val(get(options, :codex, false)), options.env));
    name="Live voice", description="Open a separate realtime audio conversation.", category="Interfaces", isdefault=false)
