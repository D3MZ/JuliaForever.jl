struct Compact <: Event
    summary::String
end

function compact(session::Session, summary::AbstractString)
    history = session.history
    users = findall(event -> event isa UserMessage, history)
    replies = findall(event -> event isa FinalResponse, history)
    indices = sort!(unique!([users; collect(Iterators.take(Iterators.reverse(replies), 1))]))
    ContextSelection(indices, String(summary), length(history))
end

beginrun(run::Run, input::Compact) = all(signal[] for signal in run.control) ? compactrun(run, input) : ()

function compactrun(run, input)
    session = run.initial
    event = run.agent.plugins.compaction(session, input.summary)
    publish(run, session, :compaction, "Context compacted.")
    commitstep(run, session, (event,))
end

nextactions(::ContextSelection) = ()
eventlabel(::ContextSelection) = "Context selected"
eventtext(event::ContextSelection) = event.summary

struct Compaction <: Component end
implementation(::Compaction) = compact
dependencies(::Type{Compaction}) = (:context,)
