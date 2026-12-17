abstract type Event end
abstract type Action end

abstract type Failure <: Event end

struct RunFailure <: Failure
    message::String
end

struct ActionResult{T} <: Event
    id::Symbol
    value::T
end

struct UserMessage{T} <: Event
    content::T
end

struct FinalResponse{T,U,N} <: Event
    content::T
    usage::U
    native::N
end

FinalResponse(content; usage=EMPTYUSAGE, native=nothing) = FinalResponse(content, usage, native)

struct ToolCall{T}
    id::Symbol
    name::Symbol
    arguments::T
end

struct ToolRequests{T<:Tuple,C,U,N} <: Event
    calls::T
    content::C
    usage::U
    native::N
end

ToolRequests(calls::Tuple; content="", usage=EMPTYUSAGE, native=nothing) = ToolRequests(calls, content, usage, native)
modelreply(content, ::Tuple{}, usage, native) = FinalResponse(content; usage, native)
modelreply(content, calls::Tuple, usage, native) = ToolRequests(calls; content, usage, native)

struct Output{O<:Object,V}
    object::O
    preview::V
end

struct ToolResult{T<:Output}
    id::Symbol
    value::T
end

struct ToolFailure
    error::String
    stack::Vector{String}
end

struct ToolsCompleted{T<:Tuple} <: Event
    results::T
end

struct Infer <: Action end

struct ExecuteTools{T<:Tuple} <: Action
    calls::T
end

struct StreamDelta
    kind::Symbol
    text::String
end

# A reader owns a fixed prefix. Growth publishes a new backing store only after
# copying that prefix; published slots never change, even when a run forks.
mutable struct EventLog
    @atomic entries::Memory{Event}
end

struct History <: AbstractVector{Event}
    log::Lockable{EventLog,ReentrantLock}
    count::Int
end

History(entries::Vector{Event}) = History(Lockable(EventLog(Memory{Event}(entries))), length(entries))
Base.size(history::History) = (history.count,)
Base.IndexStyle(::Type{History}) = IndexLinear()
function Base.getindex(history::History, i::Int)
    @boundscheck checkbounds(history, i)
    entries = @atomic :acquire history.log.value.entries
    @inbounds entries[i]
end

function extend!(history::History, events)
    lock(history.log) do log
        entries = @atomic log.entries
        n = length(history)
        stop = n + length(events)
        if isassigned(entries, n + 1)
            # Replaying a commit shares its original slots. A divergent branch
            # owns its prefix from the first write onward.
            same = isassigned(entries, stop) && all(i -> entries[n+i] === events[i], eachindex(events))
            same ? History(history.log, stop) : History(append!(collect(history), events))
        else
            destination = stop > length(entries) ? copyto!(Memory{Event}(undef, nextpow(2, stop)), entries) : entries
            for i in eachindex(events)
                destination[n+i] = events[i]
            end
            destination === entries || (@atomic :release log.entries = destination)
            History(history.log, stop)
        end
    end
end

struct Session
    id::Symbol
    history::History
end

Session(id::Symbol) = Session(id, History(Event[]))
@nospecializeinfer Session(id::Symbol, @nospecialize(history::Union{Tuple,AbstractVector})) = Session(id, History(collect(Event, history)))
events(session::Session) = session.history

@nospecializeinfer appendhistory(session::Session, @nospecialize(events::Tuple{Vararg{Event}})) = Session(session.id, extend!(session.history, events))

fork(session::Session, id::Symbol; select=identity) = Session(id, select(session.history))

struct Commit{T<:Tuple}
    run::Symbol
    previous::Session
    events::T
end

restore(commit::Commit) = appendhistory(commit.previous, commit.events)

struct Notice{T}
    session::Symbol
    run::Symbol
    kind::Symbol
    value::T
    at_ns::UInt64
    chat::Symbol
end

Notice(session, run, kind, value, at_ns) = Notice(session, run, kind, value, at_ns, session)
Notice(session, run, kind, value) = Notice(session, run, kind, value, time_ns())

struct Invocation{Role,T,F}
    operation::Symbol
    arguments::T
    callback::F
end

Invocation{Role}(operation::Symbol, arguments, callback) where Role = Invocation{Role,typeof(arguments),typeof(callback)}(operation, arguments, callback)

struct SpawnIntent{T}
    session::Session
    input::UserMessage{T}
    watch::Bool
end

# A coordinator follow-up continues a worker; it is not a new notebook post.
struct Followup{T} <: Event
    input::UserMessage{T}
end

struct SendIntent{T}
    agent::String
    input::UserMessage{T}
    watch::Bool
end

struct WatchIntent
    agent::String
end

struct StopIntent
    agent::String
end

struct StatusIntent
    agent::Union{Nothing,String}
end

struct Assignment
    agent::String
    run::Symbol
    watch::Bool
end

struct Deliver <: Action
    text::String
end
