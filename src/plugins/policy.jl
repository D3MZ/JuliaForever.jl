isreceipt(::Event) = false
isreceipt(::ActionResult) = true
step(history, ::Nothing) = nothing
step(history, index::Int) = history[index]
step(history::Tuple) = step(history, findlast(!isreceipt, history))

nextactions(session::Session) = nextactions(session.history)
nextactions(history::Tuple) = nextactions(step(history))
nextactions(::Union{Nothing,Failure}) = ()
nextactions(::UserMessage) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)
nextactions(::ToolsCompleted) = (Infer(),)
nextactions(::FinalResponse) = ()
nextactions(::ContextChanged) = ()

builtin!(:policy, _ -> nextactions; name="Run policy", description="Choose the next actions for an agent.", category="Core")
