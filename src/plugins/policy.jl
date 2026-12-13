isreceipt(::Event) = false
isreceipt(::ActionResult) = true
isaction(event::Event) = !isreceipt(event)
step(history, ::Nothing) = nothing
step(history, index::Int) = history[index]
step(history::Tuple) = step(history, findlast(!isreceipt, history))

nextactions(session::Session) = nextactions(session.history)
nextactions(history::Tuple) = nextactions(step(history), step(history, findlast(isaction, history)))
nextactions(event, latest) = nextactions(event)
nextactions(::Union{Nothing,Failure,FinalResponse}) = ()
nextactions(::Union{UserMessage,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
