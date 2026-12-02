spawnplan(request) = spawnplan(Val(request.operation), request)

function spawnplan(::Val{:spawn}, request)
    arguments = request.arguments
    selection = history -> Tuple(Iterators.take(history, get(arguments, :through, 0)))
    id = Symbol(arguments.name)
    SpawnIntent(fork(request.session, id; select=selection), UserMessage(arguments.prompt), id)
end

spawnplan(::Val{:result}, request) = ResultIntent(Symbol(request.arguments.name))
spawnplan(::Val{:status}, request) = StatusIntent()
