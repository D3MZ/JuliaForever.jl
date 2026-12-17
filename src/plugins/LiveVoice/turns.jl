mutable struct Subtitle
    speaker::String
    text::String
end

struct VoiceTurn
    id::String
    speech::String
    previous::String
end

@kwdef mutable struct VoiceTurns{C,R}
    caption::C
    respond::R
    caption_seconds::Int
    visible::String = ""
    partial::Dict{String,Subtitle} = Dict{String,Subtitle}()
    latest::VoiceTurn = VoiceTurn("", "", "")
    pending::Dict{String,Vector{String}} = Dict{String,Vector{String}}()
    sent::Set{String} = Set{String}()
end

function subtitle!(turns, id, speaker, delta)
    line = get!(turns.partial, id) do
        turns.visible = id
        Subtitle(speaker, "")
    end
    line.text *= delta
    turns.visible == id && turns.caption(speaker, strip(line.text))
end

function transcript!(turns, id, speaker, text, active)
    line = pop!(turns.partial, id, nothing)
    if isnothing(line) || turns.visible == id
        turns.visible = id
        (isnothing(line) || line.text != text) && turns.caption(speaker, strip(text))
        Timer(turns.caption_seconds) do _
            turns.visible == id && active() && turns.caption(speaker, "")
        end
    end
    if speaker == "You" && id != turns.latest.id
        turns.latest = VoiceTurn(id, strip(text), turns.latest.speech)
        haskey(turns.pending, id) && handoff!(turns, id, pop!(turns.pending, id), active)
    end
end

# A provider may propose a handoff before the speaker finishes. Only the
# completed user turn authorizes an intent check, never the proposed fragment.
function handoff!(turns, id, calls, active)
    if id ∉ turns.sent
        if id == turns.latest.id
            push!(turns.sent, id)
            isempty(turns.latest.speech) || delegatevoice!(turns.respond, turns.latest, calls, active)
        else
            turns.pending[id] = calls
        end
    end
end
