const DICTATION_RATE = 16_000

function wave(audio, sample_rate)
    bytes = UInt32(length(audio))
    rate = UInt32(sample_rate)
    io = IOBuffer()
    write(io, "RIFF", htol(bytes + UInt32(36)), "WAVEfmt ", htol(UInt32(16)), htol(UInt16(1)), htol(UInt16(1)),
        htol(rate), htol(rate * UInt32(2)), htol(UInt16(2)), htol(UInt16(16)), "data", htol(bytes), audio)
    take!(io)
end

struct Dictation end
(::Dictation)(audio) = codextranscribe(audio)

component(::Type{Dictation}, options) = DraftAction("Dictate", Dictation())
componentcategory(::Type{Dictation}) = "Interfaces"
componentdefault(::Type{Dictation}) = false
