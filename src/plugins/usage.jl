const EMPTYUSAGE = (input=0, output=0, cached=0, reasoning=0)
eventusage(::Event) = EMPTYUSAGE
eventusage(event::Union{FinalResponse,ToolRequests}) = event.usage
cost(::Nothing, totals) = nothing
cost(prices, totals) = ((totals.input - totals.cached) * prices.input + totals.cached * prices.cached + totals.output * prices.output) / 1_000_000

function usage(request)
    values = map(eventusage, request.history)
    totals = NamedTuple{keys(EMPTYUSAGE)}(Tuple(sum(get(value, key, 0) for value in values; init=0) for key in keys(EMPTYUSAGE)))
    merge(totals, (; cost=cost(request.prices, totals)))
end
