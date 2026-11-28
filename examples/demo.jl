using Components, JuliaForever5

respond(::UserMessage) = ToolRequests((ToolCall(:calculation, :julia, (code="20 + 22",)), ToolCall(:command, :shell, (command="printf shell-ready",))))
respond(event::ToolsCompleted) = FinalResponse(join(("$(result.id) = $(result.value)" for result in event.results), "; "))
fixture(request, emit) = (emit(StreamDelta(:text, "Working")); respond(last(request.history)))

mktempdir() do directory
    plugins = merge(baseplugins(; root=directory, directory=joinpath(directory, "journal")), (; provider=fixture, authentication=Returns(()), logging=Returns(nothing)))
    runtime = Runtime()
    register!(runtime, components(plugins)...)
    agent = AgentSpec(pluginvalues(runtime, keys(plugins)), defaultsettings())

    handles = swarm(agent, (
        first=(session=Session(:first), input=UserMessage("Evaluate Julia and run the shell tool."), id=:first),
        second=(session=Session(:second), input=UserMessage("Run independently with the same interface."), id=:second),
    ))
    sessions = map(fetch, handles)
    foreach(session -> println(plainview(session)), sessions)

    replacement = Component(:provider; provides=(Service{:provider},)) do
        Service{:provider}((request, emit) -> FinalResponse("Replacement received $(length(request.history)) committed events.")), Returns(nothing)
    end
    replace!(runtime, replacement)
    updated = AgentSpec(pluginvalues(runtime, keys(plugins)), agent.settings)
    child = fork(sessions.first, :child; select=identity)
    continued = fetch(spawnrun(updated, child, UserMessage("Continue from the selected prefix."); id=:child))
    recovered = restore(plugins.journal(:load, :child))
    println(plainview(continued))
    println("Restored $(length(recovered.history)) events. Default worker threads: $(Threads.nthreads(:default)).")
    close(runtime)
end
