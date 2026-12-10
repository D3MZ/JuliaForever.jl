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

function LiveVoice(env; settings=DEFAULTS.live_voice)
    LiveVoice(env[credentialname(Val(:openai))], get(env, "JULIAFOREVER_REALTIME_MODEL", settings.model),
        get(env, "JULIAFOREVER_REALTIME_VOICE", settings.voice), get(env, "JULIAFOREVER_REALTIME_TRANSCRIPTION", settings.transcription),
        get(env, "JULIAFOREVER_REALTIME_INSTRUCTIONS", settings.instructions))
end

(voice::LiveVoice)(arguments...) = livevoice(voice, arguments...)
include("realtime.jl")

voicebackend(::Val{true}, env, settings) = CodexVoice(env; settings)
voicebackend(::Val{false}, env, settings) = LiveVoice(env; settings)

component(::Type{LiveVoice}, options) = SessionLauncher("Live voice", voicebackend(Val(get(options, :codex, false)), options.env, get(options, :voice, DEFAULTS.live_voice)))
componentname(::Type{LiveVoice}) = :live_voice
componentcategory(::Type{LiveVoice}) = "Interfaces"
componenttitle(::Type{LiveVoice}) = "Live voice"
componentdefault(::Type{LiveVoice}) = false
