using UUIDs: UUID, uuid4

const EMPTYUSAGE = (; input=0, output=0, cached=0, reasoning=0)
cost(::Nothing, totals) = nothing
cost(prices, totals) = ((totals.input - totals.cached) * prices.input + totals.cached * prices.cached + totals.output * prices.output) / 1_000_000

addusage(totals, ::Event) = totals
addusage(totals, event::Union{FinalResponse,ToolRequests}) =
    NamedTuple{keys(EMPTYUSAGE)}(map(name -> totals[name] + get(event.usage, name, 0), keys(EMPTYUSAGE)))

Base.@nospecializeinfer function usage(@nospecialize(request))
    totals, history, prices = EMPTYUSAGE, getfield(request, :history), getfield(request, :prices)
    amount = nothing
    for index in 1:length(history)
        event = history[index]
        totals = addusage(totals, event)
        prices === nothing && (amount = addcost(amount, responsecost(nothing, event)))
    end
    (; totals..., cost=prices === nothing ? amount : cost(prices, totals))
end

function responseusage(event)
    native = event.native
    native isa NamedTuple || return (; cache_write=0, usd=nothing, model_id=nothing, context_window=nothing)
    protocol = get(native, :protocol, nothing)
    if protocol === :chatgpt
        block = first(native.blocks)
        reported = get(block, :usage, (;))
        return (; cache_write=get(reported, :cacheWrite, 0), usd=rate(get(asobject(get(reported, :cost, nothing)), :total, nothing)),
            model_id=get(native, :model_id, get(block, :model, nothing)), context_window=get(native, :context_window, nothing))
    end
    cache_write = get(native, :cache_write, 0)
    model_id = get(native, :model_id, nothing)
    reported = rate(get(native, :usd, nothing))
    usd = reported === nothing ? get(native, :estimate, nothing) : reported
    (; cache_write, usd, model_id, context_window=get(native, :context_window, nothing))
end

responsecost(::Nothing, event::Union{FinalResponse,ToolRequests}) = responseusage(event).usd
responsecost(prices, event::Union{FinalResponse,ToolRequests}) = cost(prices, addusage(EMPTYUSAGE, event))
responsecost(prices, ::Event) = nothing
addcost(total, amount) = amount === nothing ? total : total === nothing ? amount : total + amount

Base.@nospecializeinfer function recordedcost(prices, @nospecialize(events::Tuple))
    total = nothing
    for i in 1:length(events)
        amount = responsecost(prices, events[i])
        total = addcost(total, amount)
    end
    total
end

struct CostBook{T}
    totals::Base.Lockable{Dict{UUID,T},ReentrantLock}
end

const USD = typeof(1 / 1_000_000)
CostBook() = CostBook(Base.Lockable(Dict{UUID,USD}()))

struct CostAccount{T}
    book::CostBook{T}
    path::Tuple{Vararg{UUID}}
    prior::Union{Nothing,T}
end

CostAccount(book::CostBook{T}, path, prior=nothing) where T = CostAccount{T}(book, path, prior)
branch(account::CostAccount) = CostAccount(account.book, (account.path..., uuid4()))

function charge!(book::CostBook, path::Tuple, amount)
    lock(book.totals) do totals
        for key in path
            totals[key] = get(totals, key, zero(amount)) + amount
        end
    end
    nothing
end

cost(account::CostAccount) = addcost(account.prior, lock(totals -> get(totals, last(account.path), nothing), account.book.totals))

disabledcallback(::Val{:usage}) = Returns(merge(EMPTYUSAGE, (; cost=nothing)))

builtin!(:usage, _ -> usage; name="Usage", description="Project provider-reported tokens and configured costs.", category="Observability")
