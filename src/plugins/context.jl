contextmap(event::Event) = history -> (history..., event)
contextmap(event::ContextChanged) = Returns((UserMessage(event.content),))
contextstep!(history::Vector{Event}, event::Event) = push!(history, event)
contextstep!(history::Vector{Event}, event::ContextChanged) = push!(empty!(history), UserMessage(event.content))

# The same chronological reduction as contextmap composition, with one local
# accumulator. History length must not become part of the compiled reducer.
Base.@nospecializeinfer function contexthistory(@nospecialize(history::Tuple))
    projected = Event[]
    sizehint!(projected, length(history))
    for index in 1:length(history)
        contextstep!(projected, history[index])
    end
    Tuple(projected)
end

function context(request)
    instructions = join((request.system, (skill.content for skill in request.skills)...), "\n\n")
    (; request.model, history=contexthistory(request.history), system=instructions, request.tools, request.headers, request.options)
end

function spawnplan(request)
    spawnplan(Val(request.operation), request)
end

function spawnplan(::Val{:spawn}, request)
    arguments = request.arguments
    selection = history -> Tuple(Iterators.take(history, get(arguments, :through, 0)))
    id = Symbol(arguments.name)
    SpawnIntent(fork(request.session, id; select=selection), UserMessage(arguments.prompt), id)
end

spawnplan(::Val{:result}, request) = ResultIntent(Symbol(request.arguments.name))
spawnplan(::Val{:status}, request) = StatusIntent()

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

isresponse(::Event) = false
isresponse(::Union{FinalResponse,ToolRequests}) = true
limits(request) = count(isresponse, request.history) < request.turns && sum(get(eventusage(event), :input, 0) + get(eventusage(event), :output, 0) for event in request.history; init=0) < request.tokens
