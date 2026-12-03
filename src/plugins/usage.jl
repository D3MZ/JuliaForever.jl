const EMPTYUSAGE = (; input=0, output=0, cached=0, reasoning=0)
eventusage(event::Union{FinalResponse,ToolRequests}) = event.usage
eventusage(::Event) = EMPTYUSAGE
cost(::Nothing, totals) = nothing
cost(prices, totals) = ((totals.input - totals.cached) * prices.input + totals.cached * prices.cached + totals.output * prices.output) / 1_000_000

addusage(totals, ::Event) = totals
addusage(totals, event::Union{FinalResponse,ToolRequests}) =
    NamedTuple{keys(EMPTYUSAGE)}(map(name -> totals[name] + get(event.usage, name, 0), keys(EMPTYUSAGE)))

Base.@nospecializeinfer function usage(@nospecialize(request))
    totals, history = EMPTYUSAGE, request.history
    for index in 1:length(history)
        totals = addusage(totals, history[index])
    end
    (; totals..., cost=cost(request.prices, totals))
end
