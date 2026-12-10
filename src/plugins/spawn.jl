spawnplan(request) = spawnplan(Val(request.operation), request)

function spawnplan(::Val{:spawn}, request)
    arguments = request.arguments
    selection = history -> Tuple(Iterators.take(history, get(arguments, :through, 0)))
    id = Symbol(arguments.name)
    SpawnIntent(fork(request.session, id; select=selection), UserMessage(arguments.prompt), id)
end

spawnplan(::Val{:result}, request) = ResultIntent(Symbol(request.arguments.name))
spawnplan(::Val{:status}, request) = StatusIntent()

builtin!(:spawn, _ -> spawnplan; name="Agents", description="Start independent agents and retrieve their results.", category="Tools",
    tools=(
        spawn=ToolSpec(:spawn, "Start an independent agent with a unique name identifying its session and run; inherit only the first through events when explicitly supplied, otherwise start with empty history. Return its handle ID immediately. Its reply arrives automatically in the conversation.", parameters((name=STRINGPROPERTY, prompt=STRINGPROPERTY, through=INTEGERPROPERTY); required=(:name, :prompt)), arguments -> Invocation{:spawn}(:spawn, arguments)),
        agentresult=ToolSpec(:agentresult, "Read a spawned agent's result explicitly.", parameters((name=STRINGPROPERTY,)), arguments -> Invocation{:spawn}(:result, arguments)),
        agents=ToolSpec(:agents, "List this run's child task states.", parameters((;)), arguments -> Invocation{:spawn}(:status, arguments)),
    ))
