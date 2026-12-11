isreceipt(::Event) = false
isreceipt(::ActionResult) = true
step(history, ::Nothing) = nothing
step(history, index::Int) = history[index]
@nospecializeinfer step(@nospecialize(history::Tuple)) = step(history, findlast(!isreceipt, history))

nextactions(session::Session) = nextactions(session.history)
@nospecializeinfer nextactions(@nospecialize(history::Tuple)) = nextactions(step(history))
nextactions(::Union{Nothing,Failure,FinalResponse}) = ()
nextactions(::Union{UserMessage,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
