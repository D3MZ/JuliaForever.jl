struct Compact <: Event
    summary::String
end

reference(journal, session::Session) = string(session.id)
reference(journal::Journal, session::Session) = "file://" * HTTP.URIs.escapepath(abspath(journalpath(journal, session.id)))

compact(session::Session, journal, summary) = isempty(strip(summary)) ? compact(session, journal, nothing) : ContextChanged(summary)

compact(session::Session, journal, ::Nothing) = isempty(session.history) ? () : ContextChanged(sprint(compacttext, session.history, reference(journal, session)))

@nospecializeinfer function compacttext(io::IO, @nospecialize(history::Tuple), journal)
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

beginrun(run::Run, input::Compact) = all(signal[] for signal in run.control) ? compactrun(run, input) : ()

function compactrun(run, input)
    session, plugins = run.initial, run.agent.plugins
    event = compactwith(get(plugins, :compaction, Returns(())), session, plugins.journal, input.summary)
    all(signal[] for signal in run.control) ? finishcompaction(run, session, event) : ()
end

compactwith(compaction, arguments...) = compaction(arguments...)
compactwith(::Nothing, arguments...) = ()

function finishcompaction(run, session, ::Union{Nothing,Tuple{}})
    publish(run, session, :compaction, "Context unchanged.")
    ()
end

function finishcompaction(run, session, event::ContextChanged)
    publish(run, session, :compaction, "Context compacted.")
    commitstep(run, session, (event,))
end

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

struct Compaction <: Component end
implementation(::Compaction) = compact

disabledcallback(::Val{:compaction}) = Returns(())
