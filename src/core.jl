abstract type Event end
abstract type Action end

struct UserMessage{T} <: Event
    content::T
end

struct FinalResponse{T} <: Event
    content::T
end

struct ToolCall{T}
    id::Symbol
    name::Symbol
    arguments::T
end

struct ToolRequests{T<:Tuple} <: Event
    calls::T

    function ToolRequests(calls::Tuple{ToolCall,Vararg{ToolCall}})
        allunique(call.id for call in calls) || throw(ArgumentError("Tool call IDs must be unique within a request"))
        new{typeof(calls)}(calls)
    end
end

struct ToolResult{T}
    id::Symbol
    value::T
end

struct ToolsCompleted{T<:Tuple} <: Event
    results::T
end

struct Infer <: Action end

struct ExecuteTools{T<:Tuple} <: Action
    calls::T
end

struct Session
    id::Symbol
    history::Tuple{Vararg{Event}}
end

Session(id::Symbol) = Session(id, ())

appendhistory(session::Session, events::Tuple{Vararg{Event}}) = Session(session.id, (session.history..., events...))

function fork(session::Session, id::Symbol; select=identity)
    id ≠ session.id || throw(ArgumentError("A fork needs a new session ID"))
    Session(id, select(session.history))
end

nextactions(session::Session) = nextactions(session.history)
nextactions(::Tuple{}) = ()
nextactions(history::Tuple) = nextactions(last(history))
nextactions(::UserMessage) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)
nextactions(::ToolsCompleted) = (Infer(),)
nextactions(::FinalResponse) = ()

struct Commit{T<:Tuple}
    run::Symbol
    previous::Session
    events::T
end

restore(commit::Commit) = appendhistory(commit.previous, commit.events)
