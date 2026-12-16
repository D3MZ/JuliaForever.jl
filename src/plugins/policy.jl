isreceipt(::Event) = false
isreceipt(::ActionResult) = true
isaction(event::Event) = !isreceipt(event)

@nospecializeinfer step(@nospecialize(history::Tuple)) = latest(!isreceipt, history)
nextactions(session::Session) = nextactions(session.history)
@nospecializeinfer nextactions(@nospecialize(history::Tuple)) = nextactions(step(history), history)
@nospecializeinfer nextactions(event::FinalResponse, @nospecialize(history::Tuple)) = nextactions(event, latest(isaction, history))
nextactions(event, history) = nextactions(event)
nextactions(::Union{Nothing,Failure,FinalResponse}) = ()
nextactions(::Union{UserMessage,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
