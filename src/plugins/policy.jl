isreceipt(::Event) = false
isreceipt(::ActionResult) = true
isaction(event::Event) = !isreceipt(event)

@nospecializeinfer step(@nospecialize(history::Tuple)) = latest(!isreceipt, history)
nextactions(session::Session) = nextactions(session.history)
@nospecializeinfer nextactions(@nospecialize(history::Tuple)) = nextactions(step(history), latest(isaction, history))
nextactions(event, latest) = nextactions(event)
nextactions(::Union{Nothing,Failure,FinalResponse}) = ()
nextactions(::Union{UserMessage,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
