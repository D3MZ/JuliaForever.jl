const EMPTYUSAGE = (input=0, output=0, cached=0, reasoning=0)
eventusage(::Event) = EMPTYUSAGE
eventusage(event::Union{FinalResponse,ToolRequests}) = event.usage
cost(::Nothing, totals) = nothing
cost(prices, totals) = ((totals.input - totals.cached) * prices.input + totals.cached * prices.cached + totals.output * prices.output) / 1_000_000

Base.@nospecializeinfer function usage(@nospecialize(request))
    input = output = cached = reasoning = 0
    history = request.history
    for i in 1:length(history)
        value = eventusage(history[i])
        input += get(value, :input, 0)
        output += get(value, :output, 0)
        cached += get(value, :cached, 0)
        reasoning += get(value, :reasoning, 0)
    end
    totals = (; input, output, cached, reasoning)
    merge(totals, (; cost=cost(request.prices, totals)))
end
