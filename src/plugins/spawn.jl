spawnplan(request) = spawnplan(Val(request.operation), request)

function spawnplan(::Val{:spawn}, request)
    arguments = request.arguments
    selection = history -> Tuple(Iterators.take(history, something(arguments.through, 0)))
    id = Symbol(arguments.name)
    SpawnIntent(fork(request.session, id; select=selection), UserMessage(arguments.prompt), id)
end

spawnplan(::Val{:result}, request) = ResultIntent(Symbol(request.arguments.name))
spawnplan(::Val{:status}, request) = StatusIntent()

struct Spawn <: Component end
implementation(::Spawn) = spawnplan

@kwdef struct SpawnAgent <: Arguments
    name::String
    prompt::String
    through::Union{Nothing,Int} = nothing
end

componenttools(::Type{Spawn}) = (
    spawn=Capability(:spawn, :spawn, "Start an independent named agent. Inherit the first through events when supplied; otherwise use empty history. Its reply arrives automatically.", SpawnAgent),
    agentresult=Capability(:spawn, :agentresult, "Read a spawned agent result.", NamedTask; operation=:result),
    agents=Capability(:spawn, :agents, "List child task states.", NoArguments; operation=:status),
)
componenttitle(::Type{Spawn}) = "Agents"
