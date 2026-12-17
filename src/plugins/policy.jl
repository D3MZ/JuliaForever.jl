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
nextactions(::Union{UserMessage,Followup,ToolsCompleted}) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)

# A pure handoff is already the answer. Join the batch in request order even
# when workers finish out of order. A subscription needs one coordinator turn.
isdirect(result) = result.value.preview isa Assignment && !result.value.preview.watch

function nextactions(event::ToolsCompleted, history)
    if !isempty(event.results) && all(isdirect, event.results)
        tickets = (result.value.preview for result in event.results)
        receipts = Iterators.takewhile(isreceipt, Iterators.reverse(history))
        results = Dict(result.run => result for receipt in receipts for result in completions(receipt))
        if !all(ticket -> haskey(results, ticket.run), tickets)
            AwaitReply()
        elseif !any(isaction, receipts) && all(ticket -> results[ticket.run].status === :complete, tickets)
            (Deliver(join((results[ticket.run].response for ticket in tickets), "\n\n")),)
        else
            (Infer(),)
        end
    else
        (Infer(),)
    end
end

struct Policy <: Component end
implementation(::Policy) = nextactions

componenttitle(::Type{Policy}) = "Run policy"
