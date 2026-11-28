module Scenarios

using JuliaForever5, Components

export evidence, fixture, recordedrun, eventtrace

function fixture(directory; provider=(request, emit) -> FinalResponse("Complete"), journal=MemoryJournal(), plugins=(;), settings=(;))
    callbacks = merge(baseplugins(; root=directory, directory=joinpath(directory, "journal")), (; provider, journal, authentication=Returns(()), logging=Returns(nothing)), plugins)
    AgentSpec(; plugins=callbacks, settings=merge(defaultsettings(), (; system="Use the selected instructions."), settings))
end

function recordedrun(agent, session, input; id=session.id)
    handle = spawnrun(agent, session, input; id)
    completed = fetch(handle)
    (; session=completed, notices=Tuple(handle.events), handle)
end

describe(event::UserMessage) = string(event.content)
describe(event::FinalResponse) = string(event.content)
describe(event::ContextChanged) = string(event.content)
describe(event::ToolRequests) = join(("$(call.id): $(call.name)$(call.arguments)" for call in event.calls), "; ")
describe(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "; ")
describe(event::Event) = sprint(show, event)
eventtrace(notices) = [(; session=string(notice.session), event=string(nameof(typeof(event))), content=describe(event)) for notice in notices if notice.kind === :commit for event in notice.value.events]
componentrows(declarations) = [(; name=string(component.name), provides=join(string.(component.provides), ", "), requires=join(string.(component.requires), ", ")) for component in declarations]

const REPLYUSAGE = (input=10, output=2, cached=3, reasoning=1)
toolresponse(::UserMessage) = ToolRequests((ToolCall(:written, :write, (path="notes.txt", content="alpha\nbeta\n")),); usage=REPLYUSAGE)
toolresponse(event::ToolsCompleted) = toolresponse(Val(first(event.results).id), event)
toolresponse(::Val{:written}, event) = ToolRequests((ToolCall(:read, :read, (path="notes.txt",)), ToolCall(:listed, :list, (path=".",)), ToolCall(:found, :search, (path=".", text="beta")), ToolCall(:shell, :shell, (command="printf shell-output",)), ToolCall(:julia, :julia, (code="value = 40; value + 1",))); usage=REPLYUSAGE)
toolresponse(::Val{:read}, event) = ToolRequests((ToolCall(:continued, :julia, (code="value + 2",)),); usage=REPLYUSAGE)
toolresponse(::Val{:continued}, event) = FinalResponse("Persistent Julia result: $(only(event.results).value)"; usage=REPLYUSAGE)

function toolscenario(directory)
    skilldirectory = mkpath(joinpath(directory, "skills", "precise"))
    write(joinpath(skilldirectory, "SKILL.md"), "Preserve exact values in every tool result.")
    requests = Channel{NamedTuple}(Inf)
    provider = (request, emit) -> (put!(requests, request); emit(StreamDelta(:text, "Working")); toolresponse(last(request.history)))
    settings = (; skills=(roots=(joinpath(directory, "skills"),), selected=("precise",)))
    agent = fixture(directory; provider, settings)
    observed = recordedrun(agent, Session(:tools), UserMessage("Write, inspect, search, run a shell command, and evaluate Julia."))
    batches = filter(event -> event isa ToolsCompleted, observed.session.history)
    results = NamedTuple{Tuple(result.id for result in batches[2].results)}(Tuple(result.value for result in batches[2].results))
    modelrequests = Tuple(take!(requests) for _ in 1:4)
    separate = agent.plugins.code((; session=Session(:separate), operation=:evaluate, arguments=(code="isdefined(@__MODULE__, :value)",)))
    accounting = agent.plugins.usage((; history=observed.session.history, prices=nothing))
    priced = agent.plugins.usage((; history=observed.session.history, prices=(input=2.0, cached=0.5, output=4.0)))
    commits = Tuple(notice.value for notice in observed.notices if notice.kind === :commit)
    checks = (
        (; name="Filesystem and shell tools", passed=read(joinpath(directory, "notes.txt"), String) == "alpha\nbeta\n" && results.read == "alpha\nbeta\n" && "notes.txt" ∈ results.listed && any(match -> match.path == "notes.txt" && match.line == 2 && match.text == "beta", results.found) && results.shell == "shell-output", detail="The real tools write and read a file, list its directory, find its second line, and execute a shell command."),
        (; name="Persistent session code mode", passed=results.julia == "41" && only(batches[3].results).value == "42" && separate == "false", detail="Successive Julia tool calls share one session workspace; another session cannot see its bindings."),
        (; name="Skills and streamed inference", passed=length(loadskills(settings.skills)) == 1 && all(request -> occursin("Preserve exact values", request.system), modelrequests) && count(notice -> notice.kind === :delta, observed.notices) == 4 && modelrequests[2].history === restore(commits[3]).history, detail="A discovered SKILL.md becomes system context; streamed deltas and committed tool results reach the next provider request."),
        (; name="Provider usage and explicit prices", passed=accounting == (input=40, output=8, cached=12, reasoning=4, cost=nothing) && priced.cost == 94 / 1_000_000, detail="Usage accumulates all four model replies; cost remains unspecified until explicit input, cached, and output prices are supplied.")
    )
    (; checks, trace=eventtrace(observed.notices), session=observed.session)
end

function storagescenario(directory)
    journal = Journal(joinpath(directory, "journal"))
    agent = fixture(directory; journal)
    first = recordedrun(agent, Session(:stored), UserMessage("Remember the original turn."))
    bytes = read(joinpath(journal.directory, "stored.jls"))
    compacted = recordedrun(agent, first.session, ContextChanged("Summary of the original turn."); id=:compacted)
    continued = recordedrun(agent, compacted.session, UserMessage("Continue from the summary."); id=:continued)
    restored = restore(Journal(journal.directory)(:load, :stored))
    projected = contexthistory(continued.session.history)
    freshbytes = read(joinpath(journal.directory, "stored.jls"))
    checks = (
        (; name="Disk journal and restoration", passed=restored.id === :stored && map(describe, restored.history) == map(describe, continued.session.history) && freshbytes[begin:length(bytes)] == bytes && :stored ∈ journal(:list, nothing), detail="An independently opened journal restores the complete session; later commits preserve the existing file bytes."),
        (; name="Compaction preserves original history", passed=continued.session.history[begin:length(first.session.history)] === first.session.history && length(continued.session.history) == 5 && map(describe, projected) == ("Summary of the original turn.", "Continue from the summary.", "Complete"), detail="Compaction appends a context marker. Request projection uses the summary while the original journal events remain intact.")
    )
    (; checks, trace=eventtrace((first.notices..., compacted.notices..., continued.notices...)))
end

function slotscenario(directory)
    agent = fixture(directory)
    names = keys(agent.plugins)
    runtime = Runtime()
    declarations = components(agent.plugins)
    register!(runtime, declarations...)
    original = pluginvalues(runtime, names)
    columns = map(names) do name
        replacement = Returns(Val(name))
        component = Component(name; provides=(Service{name},)) do
            Service{name}(replacement), Returns(nothing)
        end
        replace!(runtime, component)
        changed = pluginvalues(runtime, names)
        column = Tuple(getproperty(changed, other) !== getproperty(original, other) for other in names)
        restorecomponent = Component(name; provides=(Service{name},)) do
            Service{name}(getproperty(original, name)), Returns(nothing)
        end
        replace!(runtime, restorecomponent)
        column
    end
    matrix = (; labels=string.(names), rows=Tuple(Tuple(column[index] for column in columns) for index in eachindex(names)))
    observed = recordedrun(AgentSpec(; plugins=pluginvalues(runtime, names), settings=agent.settings), Session(:slots), UserMessage("Run after independent replacements."))
    registered = length(snapshot(runtime).registered)
    unregister!(runtime, :logging)
    preserved = pluginvalues(runtime, Tuple(filter(!=(:logging), names)))
    checks = (
        (; name="Independent plugin replacement", passed=all(isempty(component.requires) for component in declarations) && all(matrix.rows[index][other] == (index == other) for index in eachindex(names) for other in eachindex(names)) && last(observed.session.history).content == "Complete", detail="All 20 base Components have no service dependencies; replacing each implementation changes exactly its own slot."),
        (; name="Independent plugin removal", passed=registered == 20 && length(snapshot(runtime).registered) == 19 && all(getproperty(preserved, name) === getproperty(original, name) for name in keys(preserved)), detail="Unregistering logging preserves every unrelated plugin instance; no derived agent or interpreter component is rebuilt.")
    )
    close(runtime)
    (; checks, trace=eventtrace(observed.notices), components=componentrows(declarations), matrix)
end

extensionresponse(::UserMessage) = ToolRequests((ToolCall(:custom, :echo, (text="plugin value",)),))
extensionresponse(event::ToolsCompleted) = FinalResponse(only(event.results).value)

function extensionscenario(directory)
    echo = ToolSpec(:echo, "Return the supplied value.", (type="object", properties=(text=(type="string",),), required=("text",)), arguments -> Invocation{:echo}(:echo, arguments))
    calls = Base.Lockable(Symbol[])
    extension = request -> lock(calls) do values
        push!(values, request.session.id)
        uppercase(request.arguments.text)
    end
    agent = fixture(directory; provider=(request, emit) -> extensionresponse(last(request.history)), plugins=(echo=extension,), settings=(tools=merge(basetools(), (; echo)),))
    observed = recordedrun(agent, Session(:extension), UserMessage("Use the additional tool."))
    checks = ((; name="Additional capability without core edits", passed=last(observed.session.history).content == "PLUGIN VALUE" && lock(copy, calls) == [:extension], detail="A new ToolSpec routes an Invocation to an added plugin slot; the unchanged core commits its result and completes the run."),)
    (; checks, trace=eventtrace(observed.notices))
end

spawnresponse(event::UserMessage) = spawnresponse(Val(Symbol(event.content)))
spawnresponse(::Val{:parent}) = ToolRequests((ToolCall(:spawned, :spawn, (name="worker", prompt="child", through=1)),))
spawnresponse(::Val{:freshparent}) = ToolRequests((ToolCall(:spawned, :spawn, (name="freshworker", prompt="child")),))
spawnresponse(::Val{:child}) = FinalResponse("Child result")
spawnresponse(event::ToolsCompleted) = spawnresponse(Val(first(event.results).id), event)
spawnresponse(::Val{:spawned}, event) = ToolRequests((ToolCall(:retrieved, :agentresult, (name=only(event.results).value.run,)), ToolCall(:listed, :agents, (;))))
spawnresponse(::Val{:retrieved}, event) = FinalResponse(first(event.results).value.response)

function spawnscenario(directory)
    agent = fixture(directory; provider=(request, emit) -> spawnresponse(last(request.history)))
    observed = recordedrun(agent, Session(:parent), UserMessage("parent"))
    child = lock(children -> children[:worker], observed.handle.children)
    childsession = fetch(child)
    results = only(filter(event -> event isa ToolsCompleted && first(event.results).id === :retrieved, observed.session.history)).results
    fresh = recordedrun(agent, Session(:freshparent), UserMessage("freshparent"))
    freshchild = lock(children -> children[:freshworker], fresh.handle.children)
    freshsession = fetch(freshchild)
    checks = (
        (; name="Spawn, status, and explicit result retrieval", passed=first(results).value == (session="worker", response="Child result") && only(last(results).value).run == "worker" && last(observed.session.history).content == "Child result" && length(observed.session.history) == 6 && map(describe, childsession.history) == ("parent", "child", "Child result"), detail="An agent starts a child with an explicit one-event prefix, lists its task, and retrieves its final value through the public tool API; child events stay in the child's history."),
        (; name="Child context is explicitly selected", passed=map(describe, freshsession.history) == ("child", "Child result") && last(fresh.session.history).content == "Child result", detail="Omitting through starts an independent conversation; the child does not inherit the parent's in-progress tool call.")
    )
    (; checks, trace=eventtrace((observed.notices..., Tuple(child.events)..., fresh.notices..., Tuple(freshchild.events)...)), sessions=(observed.session, childsession, fresh.session, freshsession))
end

function hostscenario(directory)
    profile = joinpath(directory, "profile.toml")
    write(profile, "system = \"Loaded profile\"\n[model]\nprotocol = \"chat\"\nendpoint = \"http://127.0.0.1/fixture\"\nmodel = \"configured-model\"\n")
    base = fixture(directory)
    configured = configuredagent(profile; plugins=base.plugins, overrides=(system="Explicit override",))
    host = Host(configured; session=Session(:host))
    original = fetch(submit(host, "A complete turn"))
    child = submit(host, "/fork review 2")
    selected = submit(host, "/skills precise")
    model = submit(host, "/model replacement-model")
    submit(host, "/new separate")
    resumed = fetch(submit(host, "/resume host"))
    compacted = fetch(submit(host, "/compact Retained summary"))
    checks = (
        (; name="Profiles, commands, and history selection", passed=configured.settings.system == "Explicit override" && configured.settings.model.model == "configured-model" && child.id === :review && child.history === original.history && selected == "precise" && occursin("replacement-model", model) && resumed.id === :host && compacted.history[begin:2] === original.history && hoststate(host).agent.settings.skills.selected == ("precise",), detail="A TOML profile and explicit override configure a live host; slash commands fork, select skills/model, switch, restore, and compact sessions."),
        (; name="Independent presentation projections", passed=occursin("Retained summary", plainview(compacted)) && terminalview(compacted).session === :host && jsonview(compacted).session == "host" && commandcompletions("/mo") == ["/model"] && keycommand((:enter, '\0')) === :submit, detail="Terminal, plain text, and JSON views project the same committed history; command completion and key mapping remain separate policies.")
    )
    notices = Tuple(take!(channel) for channel in Iterators.takewhile(isready, Iterators.repeated(host.events)))
    (; checks, trace=eventtrace(notices))
end

function limitscenario(directory)
    calls = Ref(0)
    request = ToolRequests((ToolCall(:unused, :write, (path="unused.txt", content="unused")),); usage=(input=5, output=1, cached=0, reasoning=0))
    agent = fixture(directory; provider=(history, emit) -> (calls[] += 1; request), settings=(limits=(turns=1, tokens=Inf),))
    observed = recordedrun(agent, Session(:limited), UserMessage("Stop at the configured model-turn limit."))
    checks = ((; name="Limits stop at action boundaries", passed=calls[] == 1 && length(observed.session.history) == 2 && !isfile(joinpath(directory, "unused.txt")), detail="The pure limit policy stops after one model reply, before executing its requested external tool."),)
    (; checks, trace=eventtrace(observed.notices))
end

include("contracts.jl")

function evidence()
    scenarios = map(Function[toolscenario, storagescenario, slotscenario, extensionscenario, spawnscenario, hostscenario, limitscenario]) do scenario
        mktempdir(scenario)
    end
    checks = collect(Iterators.flatten(scenario.checks for scenario in scenarios))
    (; checks, contracts=contractevidence(checks), trace=collect(Iterators.flatten(scenario.trace for scenario in scenarios)), components=scenarios[3].components, matrix=scenarios[3].matrix, session=first(scenarios).session, sessions=(first(scenarios).session, scenarios[5].sessions...))
end

end
