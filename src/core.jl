abstract type Event end
abstract type Action end

struct UserMessage{T} <: Event
    content::T
end

struct FinalResponse{T,U,N} <: Event
    content::T
    usage::U
    native::N
end

FinalResponse(content; usage=(input=0, output=0, cached=0, reasoning=0), native=nothing) = FinalResponse(content, usage, native)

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

ToolRequests(calls::Tuple; content="", usage=(input=0, output=0, cached=0, reasoning=0), native=nothing) = ToolRequests(calls, content, usage, native)
modelreply(content, ::Tuple{}, usage, native) = FinalResponse(content; usage, native)
modelreply(content, calls::Tuple, usage, native) = ToolRequests(calls; content, usage, native)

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

struct StreamDelta
    kind::Symbol
    text::String
end

struct ContextChanged{T} <: Event
    content::T
end

struct Session
    id::Symbol
    history::Tuple{Vararg{Event}}
end

Session(id::Symbol) = Session(id, ())

appendhistory(session::Session, events::Tuple{Vararg{Event}}) = Session(session.id, (session.history..., events...))

fork(session::Session, id::Symbol; select=identity) = Session(id, select(session.history))
compact(session::Session, summary) = appendhistory(session, (ContextChanged(summary),))

nextactions(session::Session) = nextactions(session.history)
nextactions(::Tuple{}) = ()
nextactions(history::Tuple) = nextactions(last(history))
nextactions(::UserMessage) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)
nextactions(::ToolsCompleted) = (Infer(),)
nextactions(::FinalResponse) = ()
nextactions(::ContextChanged) = ()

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
end

struct ToolSpec{P,F}
    name::Symbol
    description::String
    parameters::P
    plan::F
end

struct Invocation{Role,T}
    operation::Symbol
    arguments::T
end

Invocation{Role}(operation::Symbol, arguments) where Role = Invocation{Role,typeof(arguments)}(operation, arguments)

struct SpawnIntent
    session::Session
    input::UserMessage
    id::Symbol
end

struct ResultIntent
    id::Symbol
end

struct StatusIntent end
