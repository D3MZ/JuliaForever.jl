struct Compact <: Event
    summary::String
end

reference(journal, session::Session) = string(session.id)
reference(journal::Journal, session::Session) = "file://" * HTTP.URIs.escapepath(abspath(journalpath(journal, session.id)))

function compact(session::Session, journal, summary)
    isempty(strip(summary)) ? compact(session, journal, nothing) : ContextChanged(summary)
end

function compact(session::Session, journal, ::Nothing)
    isempty(session.history) ? nothing : ContextChanged(sprint(compacttext, session.history, reference(journal, session)))
end

Base.@nospecializeinfer function compacttext(io::IO, @nospecialize(history::Tuple), journal)
    println(io, "Full session history: ", journal)
    println(io, "Use `sessionhistory()` in the Julia workspace to inspect the original events when needed.")
    println(io, "\nUser messages:")
    reply = ""
    for index in 1:length(history)
        event = history[index]
        event isa UserMessage && println(io, eventtext(event))
        event isa FinalResponse && (reply = eventtext(event))
    end
    print(io, "\nLatest assistant reply:\n", reply)
end

function beginrun(run::Run, input::Compact)
    all(signal[] for signal in run.control) || return nothing
    session, plugins = run.initial, run.agent.plugins
    event = plugins.compaction(session, plugins.journal, input.summary)
    all(signal[] for signal in run.control) ? finishcompaction(run, session, event) : nothing
end

function finishcompaction(run, session, ::Nothing)
    publish(run, session, :compaction, "Context unchanged.")
    nothing
end

function finishcompaction(run, session, event::ContextChanged)
    publish(run, session, :compaction, "Context compacted.")
    commitstep(run, session, (event,))
end

# Keep old Fast-model compaction records readable.
struct ContextSummary <: Event
    content::String
    retain::Int
end

nextactions(::ContextSummary) = ()
eventlabel(::Union{ContextChanged,ContextSummary}) = "Context compacted"
eventtext(event::Union{ContextChanged,ContextSummary}) = string(event.content)

function contextstep!(history::Vector{Event}, event::ContextSummary)
    start = max(1, length(history) + 1 - event.retain)
    retained = history[start:end]
    empty!(history)
    push!(history, UserMessage("Summary of earlier conversation:\n" * event.content))
    append!(history, retained)
end

disabledcallback(::Val{:compaction}) = nothing

builtin!(:compaction, _ -> compact; name="Compaction", description="Compact model context without discarding journal history.", category="Core")
