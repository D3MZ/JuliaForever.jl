spawnplan(request) = spawnplan(Val(request.operation), request)

function spawnplan(::Val{:spawn}, request)
    arguments = request.arguments
    selection = history -> Tuple(Iterators.take(history, get(arguments, :through, 0)))
    id = Symbol(arguments.name)
    SpawnIntent(fork(request.session, id; select=selection), UserMessage(arguments.prompt), id)
end

spawnplan(::Val{:result}, request) = ResultIntent(Symbol(request.arguments.name))
spawnplan(::Val{:status}, request) = StatusIntent()

struct Spawn <: Component end
implementation(::Spawn) = spawnplan

componenttools(::Type{Spawn}) = (
        spawn=ToolSpec(:spawn, :spawn, "Start an independent agent with a unique name identifying its session and run; inherit only the first through events when explicitly supplied, otherwise start with empty history. Return its handle ID immediately. Its reply arrives automatically in the conversation.", (name=STRINGPROPERTY, prompt=STRINGPROPERTY, through=INTEGERPROPERTY); required=(:name, :prompt)),
        agentresult=ToolSpec(:spawn, :agentresult, "Read a spawned agent's result explicitly.", (name=STRINGPROPERTY,); operation=:result),
        agents=ToolSpec(:spawn, :agents, "List this run's child task states.", (;); operation=:status),
    )
componenttitle(::Type{Spawn}) = "Agents"
