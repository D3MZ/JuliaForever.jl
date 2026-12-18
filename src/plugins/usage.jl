const EMPTYUSAGE = (; input=0, output=0, cached=0, reasoning=0)
cost(::Nothing, totals) = nothing
cost(prices, totals) = ((totals.input - totals.cached) * prices.input + totals.cached * prices.cached + totals.output * prices.output) / 1_000_000

@nospecializeinfer addusage(totals, @nospecialize(::Event)) = totals
@nospecializeinfer addusage(totals, @nospecialize(event::Union{FinalResponse,ToolRequests})) = addtokens(totals, getfield(event, :usage))
addtokens(totals, usage) = NamedTuple{keys(EMPTYUSAGE)}(map(name -> totals[name] + get(usage, name, 0), keys(EMPTYUSAGE)))

@nospecializeinfer usage(@nospecialize(request)) = meter(getfield(request, :history), getfield(request, :prices))

@nospecializeinfer function meter(@nospecialize(history), prices, at=indexer(history))
    totals, amount = EMPTYUSAGE, nothing
    for index in 1:length(history)
        event = at(history, index)
        totals = addusage(totals, event)
        prices === nothing && (amount = addcost(amount, prices, event))
    end
    (; totals..., cost=prices === nothing ? amount : cost(prices, totals))
end

@nospecializeinfer responseusage(@nospecialize(event)) = nativeusage(getfield(event, :native))
nativeusage(native) = (; cache_write=0, usd=nothing, model_id=nothing, context_window=nothing)
# The blocks field is a different tuple type for every sequence of provider items.
@nospecializeinfer field(@nospecialize(record::NamedTuple), key, default) = Base.@invoke get(record::NamedTuple, key, default)
@nospecializeinfer nativeusage(@nospecialize(native::NamedTuple)) = nativeusage(native, Val(field(native, :protocol, nothing)))
@nospecializeinfer function nativeusage(@nospecialize(native), ::Val{:chatgpt})
    block = first(getfield(native, :blocks))
    reported = get(block, :usage, (;))
    (; cache_write=get(reported, :cacheWrite, 0), usd=rate(get(asobject(get(reported, :cost, nothing)), :total, nothing)),
        model_id=field(native, :model_id, get(block, :model, nothing)), context_window=field(native, :context_window, nothing))
end

@nospecializeinfer function nativeusage(@nospecialize(native), protocol)
    cache_write = field(native, :cache_write, 0)
    model_id = field(native, :model_id, nothing)
    reported = rate(field(native, :usd, nothing))
    usd = reported === nothing ? field(native, :estimate, nothing) : reported
    (; cache_write, usd, model_id, context_window=field(native, :context_window, nothing))
end

@nospecializeinfer responsecost(::Nothing, @nospecialize(event::Union{FinalResponse,ToolRequests})) = responseusage(event).usd
@nospecializeinfer responsecost(prices, @nospecialize(event::Union{FinalResponse,ToolRequests})) = cost(prices, addusage(EMPTYUSAGE, event))
@nospecializeinfer responsecost(prices, @nospecialize(::Event)) = nothing

@nospecializeinfer addcost(total, prices, @nospecialize(event)) = addcost(total, responsecost(prices, event))
addcost(total, amount) = total + amount
addcost(total, ::Nothing) = total
addcost(::Nothing, amount) = amount
addcost(::Nothing, ::Nothing) = nothing

@nospecializeinfer function recordedcost(prices, @nospecialize(events::Union{Tuple,History}))
    total = nothing
    for i in 1:length(events)
        total = addcost(total, prices, events[i])
    end
    total
end

struct CostBook{T}
    totals::Lockable{Dict{UUID,T},ReentrantLock}
end

const USD = typeof(1 / 1_000_000)
CostBook() = CostBook(Lockable(Dict{UUID,USD}()))

struct CostAccount{T}
    book::CostBook{T}
    path::Tuple{Vararg{UUID}}
    prior::Union{Nothing,T}
end

CostAccount(book::CostBook{T}, path, prior=nothing) where T = CostAccount{T}(book, path, prior)
branch(account::CostAccount) = CostAccount(account.book, (account.path..., uuid4()))

function charge!(totals::Dict{UUID}, path, amount)
    for key in path
        totals[key] = get(totals, key, zero(amount)) + amount
    end
    totals
end

function charge!(book::CostBook, path, amount)
    lock(totals -> charge!(totals, path, amount), book.totals)
    book
end

cost(account::CostAccount) = addcost(account.prior, lock(totals -> get(totals, last(account.path), nothing), account.book.totals))

struct Usage <: Component end
implementation(::Usage) = usage

usage(agent::Agent, history) = usage(get(agent.plugins, :usage, nothing), history, agent.settings.prices)
usage(::Nothing, history, prices) = (; EMPTYUSAGE..., cost=nothing)
usage(meter, history, prices) = meter((; history, prices))

componentcategory(::Type{Usage}) = "Observability"
