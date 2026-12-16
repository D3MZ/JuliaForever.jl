struct Compact <: Event
    summary::String
end

function compact(session::Session, summary::AbstractString)
    history = session.history
    indices = findall(event -> event isa UserMessage, history)
    append!(indices, recent(history, event -> event isa FinalResponse))
    ContextSelection(sort!(indices), String(summary), length(history))
end

beginrun!(run::Run, input::Compact) = isactive(run) ? compactrun!(run, input) : nothing

function compactrun!(run, input)
    session = run.initial
    event = run.agent.plugins.compaction(session, input.summary)
    publish!(run, session, :compaction, "Context compacted.")
    commit!(run, session, (event,))
end

nextactions(::ContextSelection) = ()
eventlabel(::ContextSelection) = "Context selected"
eventtext(event::ContextSelection) = event.summary

struct Compaction <: Component end
implementation(::Compaction) = compact
dependencies(::Type{Compaction}) = (:context,)
