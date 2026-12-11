using JuliaForever5

respond(::UserMessage) = ToolRequests((ToolCall(:calculation, :julia, (code="20 + 22",)), ToolCall(:command, :shell, (command="printf shell-ready",))))
respond(event::ToolsCompleted) = FinalResponse(join(("$(result.id) = $(result.value)" for result in event.results), "; "))
fixture(request, emit) = (emit(StreamDelta(:text, "Working")); respond(last(request.history)))

mktempdir() do directory
    plugins = merge(baseplugins(; root=directory, directory=joinpath(directory, "journal")), (; provider=fixture, authentication=Returns(()), logging=Returns(nothing)))
    registry = PluginRegistry(plugins)
    agent = Agent(pluginprofile(registry).plugins, defaultsettings())

    handles = map(request -> submit(agent, request.session, request.input; id=request.id), (
        first=(session=Session(:first), input=UserMessage("Evaluate Julia and run the shell tool."), id=:first),
        second=(session=Session(:second), input=UserMessage("Run independently with the same interface."), id=:second),
    ))
    sessions = map(fetch, handles)
    foreach(session -> println(plainview(session)), sessions)

    provider = (request, emit) -> FinalResponse("Replacement received $(length(request.history)) committed events.")
    updated = Agent(updateplugins!(registry, (; provider)).plugins, agent.settings)
    child = fork(sessions.first, :child; select=identity)
    continued = fetch(submit(updated, child, UserMessage("Continue from the selected prefix."); id=:child))
    recovered = restore(plugins.journal(:load, :child))
    println(plainview(continued))
    println("Restored $(length(recovered.history)) events. Default worker threads: $(Threads.nthreads(:default)).")
end
