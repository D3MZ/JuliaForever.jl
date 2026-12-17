isreceipt(::Event) = false
isreceipt(::ActionResult) = true
isaction(event::Event) = !isreceipt(event)

@nospecializeinfer step(@nospecialize(history::Union{Tuple,History})) = latest(!isreceipt, history)
nextactions(session::Session) = nextactions(session.history)
@nospecializeinfer nextactions(@nospecialize(history::Union{Tuple,History})) = nextactions(step(history), history)
@nospecializeinfer nextactions(event::FinalResponse, @nospecialize(history::Union{Tuple,History})) = nextactions(event, latest(isaction, history))
nextactions(event, history) = nextactions(event)
nextactions(::Union{Nothing,Failure,FinalResponse}) = ()
nextactions(event::FinalResponse{T,U,<:NamedTuple}) where {T,U} = get(event.native, :stop_reason, nothing) == "pause_turn" ? (Infer(),) : ()
nextactions(::Union{UserMessage,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
