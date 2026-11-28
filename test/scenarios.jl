module Scenarios

using JuliaForever5
using Components

export evidence

describe(event::UserMessage) = string(event.content)
describe(event::FinalResponse) = string(event.content)
describe(event::ToolRequests) = join(("$(call.id): $(call.name)$(call.arguments)" for call in event.calls), "; ")
describe(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "; ")
describe(event::Event) = sprint(show, event)

eventtrace(commits) = [(; session=string(commit.previous.id), event=string(nameof(typeof(event))), content=describe(event)) for commit in commits for event in commit.events]
componentrows(declarations) = [(; name=string(component.name), provides=join(string.(component.provides), ", "), requires=join(string.(component.requires), ", ")) for component in declarations]

function servicecomponent(name, contract, callback; scope=())
    Component(name; scope, provides=(contract,)) do
        contract(callback), Returns(nothing)
    end
end

response(::UserMessage) = ToolRequests((ToolCall(:sum, :add, (2, 5)), ToolCall(:product, :multiply, (3, 4))))
response(event::ToolsCompleted) = FinalResponse(describe(event))

function toolscenario()
    runtime = Runtime()
    journal = Commit[]
    requests = Tuple[]
    observations = Bool[]
    order = Symbol[]
    provider = history -> (push!(order, :provider); push!(requests, history); response(last(history)))
    tools = call -> (push!(order, call.name); (; add=(+), multiply=(*))[call.name](call.arguments...))
    persist = commit -> (push!(order, :journal); push!(journal, commit))
    observe = commit -> (push!(order, :observer); push!(observations, last(journal) === commit))
    declarations = components(; provider, tools, journal=persist, observer=observe)
    register!(runtime, declarations...)

    initial = Session(:tools)
    originalagent, originaljournal, originaltools = runtime[AgentSpec], runtime[Journal], runtime[Tools]
    states = collect(Run(originalagent, initial, UserMessage("Calculate 2 + 5 and 3 × 4"); id=:toolrun))
    completed = last(states)
    results = completed.history[3].results
    expectedorder = [:journal, :observer, :provider, :journal, :observer, :add, :multiply, :journal, :observer, :provider, :journal, :observer]
    toolchecks = (
        (; name="Provider → tools → final", passed=length(states) == 4 && results[1].id === :sum && results[1].value == 7 && results[2].id === :product && results[2].value == 12 && last(completed.history).content == "sum = 7; product = 12", detail="Two tools execute in request order; the provider receives both results and completes."),
        (; name="Commit before continuation", passed=order == expectedorder && all(observations) && length(journal) == 4 && requests[2] === states[3].history, detail="Every event reaches the journal before observers or the next inference; collect(run) persists the complete run."),
        (; name="Append-only snapshots and replay", passed=all(state.history === restore(commit).history for (state, commit) in zip(states, journal)) && initial.history === () && all(states[index].history == completed.history[begin:index] for index in eachindex(states)), detail="Earlier session values remain unchanged; each recorded Commit reconstructs its observed snapshot without invoking effects.")
    )

    oldcount = length(observations)
    replacementobservations = Bool[]
    replace!(runtime, servicecomponent(:provider, Provider, Returns(FinalResponse("replacement provider"))))
    provideragent = runtime[AgentSpec]
    replace!(runtime, servicecomponent(:observer, Observer, commit -> push!(replacementobservations, last(journal) === commit)))
    replacementagent = runtime[AgentSpec]
    continued = last(collect(Run(replacementagent, completed, UserMessage("Continue with the replacement"); id=:replacementrun)))
    replacementchecks = (
        (; name="Replace provider and observer", passed=originalagent !== provideragent && provideragent !== replacementagent && runtime[Journal] === originaljournal && runtime[Tools] === originaltools && last(continued.history).content == "replacement provider", detail="Components rebuilds dependent agents while preserving the existing journal and tool services."),
        (; name="Replacement preserves history", passed=continued.history[begin:length(completed.history)] == completed.history && length(continued.history) == length(completed.history) + 2 && length(observations) == oldcount && replacementobservations == [true, true], detail="The replacement appends a new turn; only the new observer receives it and all earlier events survive.")
    )

    replaybefore = (length(requests), length(journal), length(observations), length(replacementobservations))
    restored = restore(last(journal))
    replayafter = (length(requests), length(journal), length(observations), length(replacementobservations))
    replaycheck = (; name="Replay has no effects", passed=restored.history == continued.history && restored.id === continued.id && replaybefore == replayafter, detail="Restoring the last committed snapshot leaves provider, journal, and observer counts unchanged.")
    trace = eventtrace(journal)
    close(runtime)
    (; checks=(toolchecks..., replacementchecks..., replaycheck), trace, components=componentrows(declarations), commits=journal)
end

struct PluginMessage <: Event
    content::String
end

struct Stamp <: Action
    label::Symbol
end

struct Stamped <: Event
    label::Symbol
end

JuliaForever5.nextactions(::PluginMessage) = (Stamp(:first), Stamp(:second), Infer())
JuliaForever5.execute(provider, tools, request, session::Session, action::Stamp) = Stamped(action.label)
describe(event::PluginMessage) = event.content
describe(event::Stamped) = string(event.label)

function extensionscenario()
    runtime = Runtime()
    journal = Commit[]
    requests = String[]
    request = (text -> "projected:" * text) ∘ uppercase ∘ (session -> last(session.history).content)
    provider = input -> (push!(requests, input); FinalResponse(input))
    register!(runtime, components(; provider, tools=Returns(nothing), journal=commit -> push!(journal, commit), request)...)
    states = collect(Run(runtime[AgentSpec], Session(:extension), PluginMessage("hello"); id=:extensionrun))
    events = last(states).history
    checks = (
        (; name="Third-party events and actions", passed=length(states) == 2 && length(events) == 4 && events[2].label === :first && events[3].label === :second && events[4] isa FinalResponse && length(journal[2].events) == 3, detail="A plugin adds event and action types through dispatch; the three-action batch loses no action and preserves its order."),
        (; name="Native function composition", passed=requests == ["projected:HELLO"] && last(events).content == "projected:HELLO", detail="Request projection uses ordinary f ∘ g ∘ h; the provider receives the composed result without changes to the agent core.")
    )
    trace = eventtrace(journal)
    close(runtime)
    (; checks, trace)
end

function forkscenario()
    runtime = Runtime()
    records = Base.Lockable(Commit[])
    journal = commit -> lock(records) do commits
        push!(commits, commit)
    end
    register!(runtime, components(; provider=Returns(FinalResponse("root")), tools=Returns(nothing), journal)...)
    for (scope, label) in (((:left,), "left"), ((:right,), "right"))
        declarations = components(; provider=history -> FinalResponse("$label:$(length(history))"), tools=Returns(nothing), journal, scope)
        register!(runtime, filter(component -> component.name ∈ (:provider, :interpreter, :agent), declarations)...)
    end

    parent = Session(:parent, (UserMessage("first"), FinalResponse("first complete"), UserMessage("second"), FinalResponse("second complete")))
    original = parent.history
    left = fork(parent, :left; select=history -> history[begin:2])
    right = fork(parent, :right)
    leftagent, rightagent = runtime[AgentSpec, (:left,)], runtime[AgentSpec, (:right,)]
    lefttask = Threads.@spawn last(collect(Run(leftagent, left, UserMessage("left input"); id=:leftrun)))
    righttask = Threads.@spawn last(collect(Run(rightagent, right, UserMessage("right input"); id=:rightrun)))
    leftresult, rightresult = fetch(lefttask), fetch(righttask)
    commits = lock(copy, records)
    checks = (
        (; name="Scoped provider composition", passed=last(leftresult.history).content == "left:3" && last(rightresult.history).content == "right:5" && runtime[Journal, (:left,)] === runtime[Journal] && runtime[Provider, (:left,)] !== runtime[Provider, (:right,)], detail="Each scoped agent gets its own provider and inherits the shared journal through Components dependency resolution."),
        (; name="Independent forks and native tasks", passed=parent.history === original && left.history == parent.history[begin:2] && right.history === original && leftresult.history[begin:2] == left.history && rightresult.history[begin:4] == right.history && length(leftresult.history) == 4 && length(rightresult.history) == 6 && Set(commit.previous.id for commit in commits) == Set((:left, :right)), detail="Two Threads.@spawn runs use explicitly selected context, retain separate histories, and never append to their parent.")
    )
    trace = eventtrace(commits)
    close(runtime)
    (; checks, trace)
end

function evidence()
    scenarios = (toolscenario(), extensionscenario(), forkscenario())
    (; checks=collect(Iterators.flatten(scenario.checks for scenario in scenarios)), trace=collect(Iterators.flatten(scenario.trace for scenario in scenarios)), components=first(scenarios).components)
end

end
