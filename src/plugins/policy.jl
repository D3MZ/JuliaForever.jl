isreceipt(::Event) = false
isreceipt(::ActionResult) = true
@nospecializeinfer function step(@nospecialize(history::Tuple))
    index = length(history)
    while index > 0 && isreceipt(getfield(history, index))
        index -= 1
    end
    iszero(index) ? nothing : getfield(history, index)
end

nextactions(session::Session) = nextactions(session.history)
@nospecializeinfer nextactions(@nospecialize(history::Tuple)) = nextactions(step(history))
nextactions(::Union{Nothing,Failure,FinalResponse}) = ()
nextactions(::Union{UserMessage,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
