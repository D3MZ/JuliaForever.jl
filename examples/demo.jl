using Components, JuliaForever5

respond(::UserMessage) = ToolRequests((ToolCall(:sum, :add, (left=20, right=22)), ToolCall(:product, :multiply, (left=6, right=7))))
respond(event::ToolsCompleted) = FinalResponse(join(("$(result.id) = $(result.value)" for result in event.results), "; "))

eventtext(event::UserMessage) = event.content
eventtext(event::FinalResponse) = event.content
eventtext(event::ToolRequests) = join(("$(call.id): $(call.name)$(values(call.arguments))" for call in event.calls), "; ")
eventtext(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "; ")

function observe(commit)
    for event in commit.events
        println("$(commit.previous.id)/$(commit.run)  $(nameof(typeof(event)))  $(eventtext(event))")
    end
end

records = Commit[]
functions = (add=arguments -> arguments.left + arguments.right, multiply=arguments -> arguments.left * arguments.right)
runtime = Runtime()
register!(runtime, components(provider=respond ∘ last, tools=call -> functions[call.name](call.arguments), journal=commit -> push!(records, commit), observer=observe)...)

parent = last(collect(Run(runtime[AgentSpec], Session(:parent), UserMessage("Compute 20 + 22 and 6 × 7."); id=:first)))

replacement = Component(:provider; provides=(Provider,)) do
    Provider(history -> FinalResponse("Replacement provider received $(length(history)) committed events.")), Returns(nothing)
end
replace!(runtime, replacement)

child = fork(parent, :child)
childtask = Threads.@spawn last(collect(Run(runtime[AgentSpec], child, UserMessage("Continue from this exact prefix."); id=:second)))
completed = fetch(childtask)

println("Parent: $(length(parent.history)) events. Child: $(length(completed.history)) events. Restored: $(length(restore(last(records)).history)) events.")
close(runtime)
