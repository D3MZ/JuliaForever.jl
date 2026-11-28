const CONTRACTSCENARIOS = (
    (id="workspace-effects", name="Filesystem and shell tools", roles=("tools", "files", "shell")),
    (id="session-code", name="Persistent session code mode", roles=("tools", "code")),
    (id="context-streaming", name="Skills and streamed inference", roles=("skills", "context", "provider")),
    (id="reported-usage", name="Provider usage and explicit prices", roles=("provider", "usage")),
    (id="journal-restore", name="Disk journal and restoration", roles=("journal",)),
    (id="context-compaction", name="Compaction preserves original history", roles=("context", "journal")),
    (id="tool-extension", name="Additional capability without core edits", roles=("tools", "provider", "kernel")),
    (id="child-results", name="Spawn, status, and explicit result retrieval", roles=("spawn", "tools", "kernel")),
    (id="child-context", name="Child context is explicitly selected", roles=("spawn", "context", "kernel")),
    (id="host-commands", name="Profiles, commands, and history selection", roles=("configuration", "commands", "skills", "journal")),
    (id="history-projections", name="Independent presentation projections", roles=("terminal", "web", "cli", "commands", "keybindings")),
    (id="execution-limits", name="Limits stop at action boundaries", roles=("limits", "policy", "tools", "kernel")),
)

measuredcontract(id, name, roles, passed, detail; expected="pass", source="test/contracts.jl") = (; id, name, roles, status=ifelse(passed, "pass", "fail"), expected, method="executed", detail, source)

function coherentprofilecontract(directory)
    runtime = Runtime()
    register!(runtime, components((left=Returns(1), right=Returns(1)))...)
    advance = Channel{Nothing}(0)
    writer = Threads.@spawn for generation in 2:513
        take!(advance)
        reconfigure!(runtime, components((left=Returns(generation), right=Returns(generation))); remove=(((), :left), ((), :right)))
    end
    bind(advance, writer)
    samples = map(2:513) do generation
        put!(advance, nothing)
        profile = pluginvalues(runtime, (:left, :right))
        (profile.left(), profile.right())
    end
    fetch(writer)
    final = pluginvalues(runtime, (:left, :right))
    mixed = count(!allequal, samples)
    passed = mixed == 0 && (final.left(), final.right()) == (513, 513)
    close(runtime)
    measuredcontract("coherent-profile", "Concurrent profile capture preserves a complete registry generation", ("Components", "kernel"), passed, "$(length(samples)) coordinated reader/writer rounds produced $mixed mixed-generation captures. Concurrency coverage is limited to this scheduling sample.")
end

function pinnedprofilecontract(directory)
    entered, release = Channel{Bool}(2), Channel{Bool}(2)
    original = (request, emit) -> (put!(entered, true); take!(release); FinalResponse("original"))
    agent = fixture(directory; provider=original)
    runtime = Runtime()
    register!(runtime, components(agent.plugins)...)
    host = Host(AgentSpec(pluginvalues(runtime, keys(agent.plugins)), agent.settings); session=Session(:pinned))
    active = submit(host, "active")
    take!(entered)
    queued = submit(host, "queued")
    replacement = Component(:provider; provides=(Service{:provider},)) do
        Service{:provider}((request, emit) -> FinalResponse("replacement")), Returns(nothing)
    end
    replace!(runtime, replacement)
    install!(host, AgentSpec(pluginvalues(runtime, keys(agent.plugins)), agent.settings))
    future = submit(host, "future")
    put!(release, true)
    take!(entered)
    put!(release, true)
    sessions = fetch.((active, queued, future))
    responses = map(session -> last(session.history).content, sessions)
    passed = responses == ("original", "original", "replacement") && length(last(sessions).history) == 6
    close(runtime)
    measuredcontract("run-profile-pinning", "Active and queued runs retain their submitted profile", ("provider", "kernel"), passed, "Gated active, queued, and subsequent runs returned $(join(responses, ", ")) respectively; the same-session history contains $(length(last(sessions).history)) events.")
end

function stoppedresultcontract(directory)
    entered, release = Channel{Bool}(1), Channel{Bool}(1)
    gate = ToolSpec(:gate, "Wait for release", (type="object", properties=(;), required=()), arguments -> Invocation{:gate}(:wait, arguments))
    callback = request -> (put!(entered, true); take!(release); "tool complete")
    responses = (parent=ToolRequests((ToolCall(:spawned, :spawn, (name="worker", prompt="child")),)), child=ToolRequests((ToolCall(:gated, :gate, (;)),)), retrieve=ToolRequests((ToolCall(:retrieved, :agentresult, (name="worker",)),)))
    reply(event::UserMessage) = responses[Symbol(event.content)]
    reply(::ToolsCompleted) = FinalResponse("parent complete")
    agent = fixture(directory; provider=(request, emit) -> reply(last(request.history)), plugins=(gate=callback,), settings=(tools=merge(basetools(), (; gate)),))
    host = Host(agent; session=Session(:parent))
    parent = submit(host, "parent")
    fetch(parent)
    child = lock(children -> children[:worker], parent.children)
    bind(entered, child.task)
    take!(entered)
    stop!(child)
    put!(release, true)
    stopped = fetch(child)
    continued = submit(host, "retrieve")
    completed = fetch(continued)
    outcome = only(completed.history[end - 1].results).value
    wire = JuliaForever5.jsoninput(JuliaForever5.tooloutput(outcome))
    passed = last(stopped.history) isa ToolsCompleted && outcome == (; session="worker", response=nothing, status=:stopped, history=stopped.history) && last(completed.history).content == "parent complete" && wire.status == "stopped" && wire.response === nothing
    measuredcontract("stopped-child-result", "A stopped child exposes its outcome without requiring a final response", ("spawn", "tools", "kernel"), passed, "A child stopped during a gated tool finished with $(nameof(typeof(last(stopped.history)))); a later parent retrieved status=$(outcome.status), response=$(outcome.response), and $(length(outcome.history)) history events through agentresult. The outcome also passed through the provider JSON encoder.")
end

function commandcompletioncontract(directory)
    aliases = Dict("/assist" => (; name=:help, argument=""))
    commands = text -> get(aliases, text, command(text))
    host = Host(fixture(directory; plugins=(; commands)))
    accepted = submit(host, "/assist") == submit(host, "/help")
    @assert accepted "The replacement command alias must remain executable"
    discovered = "/assist" ∈ commandcompletions("/ass")
    measuredcontract("command-discovery", "Terminal completion discovers accepted replacement commands", ("commands", "terminal"), discovered, "The replacement parser accepted /assist=$(accepted); terminal completion discovered it=$(discovered). Completion still reads the fixed built-in command vocabulary."; expected="fail")
end

function keybindingcontract(directory)
    bindings = keybindings(((:ctrl, 'x') => :edit, (:ctrl, 'z') => :cancel))
    submitted = String[]
    model = TerminalModel(text -> (push!(submitted, text); "Accepted"), Session(:bindings); bindings)
    hints = JuliaForever5.bindinghints(bindings)
    backend = terminalbuffer(model; width=120, height=20)
    displayed = JuliaForever5.Tachikoma.find_text(backend, "Ctrl+Z stop") !== nothing && JuliaForever5.Tachikoma.find_text(backend, "Ctrl+X stop") === nothing
    JuliaForever5.Tachikoma.update!(model, JuliaForever5.Tachikoma.KeyEvent(:ctrl, 'x'))
    oldsubmissions = length(submitted)
    JuliaForever5.Tachikoma.update!(model, JuliaForever5.Tachikoma.KeyEvent(:ctrl, 'z'))
    passed = displayed && occursin("Ctrl+Z stop", hints) && !occursin("Ctrl+X stop", hints) && oldsubmissions == 0 && submitted == ["/cancel"]
    measuredcontract("effective-key-hints", "Displayed shortcuts and dispatch use the same effective bindings", ("keybindings", "terminal"), passed, "The rendered terminal showed the remapped shortcut correctly=$(displayed); hint text contains Ctrl+Z stop=$(occursin("Ctrl+Z stop", hints)). Ctrl+X produced $oldsubmissions submissions and Ctrl+Z submitted $(join(submitted, ", ")).")
end

function callbackresourcecontract(directory)
    resource = IOBuffer()
    callback = text -> write(resource, text)
    runtime = Runtime()
    register!(runtime, components((resource=callback,))...)
    captured = pluginvalues(runtime, (:resource,)).resource
    captured("owned by caller")
    unregister!(runtime, :resource)
    retained = isopen(resource)
    close(resource)
    close(runtime)
    (; id="callback-resource-ownership", name="Callback wrappers leave resource ownership with the caller", roles=("Components", "kernel"), status=ifelse(retained, "boundary", "fail"), expected="boundary", method="executed", detail="After unregistering the wrapper, its captured IOBuffer remained open=$(retained). The probe closed it explicitly; components(plugins) installs a no-op shutdown callback.", source="src/components.jl")
end

function contractevidence(checks)::Vector{NamedTuple}
    observed = Dict(check.name => check for check in checks)
    inherited = map(CONTRACTSCENARIOS) do specification
        check = observed[specification.name]
        measuredcontract(specification.id, specification.name, specification.roles, check.passed, check.detail; source="test/scenarios.jl")
    end
    probes = map(Function[coherentprofilecontract, pinnedprofilecontract, stoppedresultcontract, commandcompletioncontract, keybindingcontract, callbackresourcecontract]) do probe
        mktempdir(probe)
    end
    boundaries = (
        (; id="synchronous-logging", name="Notice logging executes synchronously", roles=("logging", "kernel"), status="boundary", expected="boundary", method="source-review", detail="publish calls the logging callback before emitting each notice. The contract does not isolate runs from a slow or failing logger.", source="src/run.jl"),
        (; id="captured-resource-lifetime", name="Captured profiles do not lease external resources", roles=("Components", "kernel"), status="boundary", expected="boundary", method="source-review", detail="A run retains callable references. No ownership count postpones a separately managed service's teardown; resource acquisition, cleanup, and quiescence remain explicit responsibilities.", source="src/components.jl"),
        (; id="shared-event-consumer", name="A supplied event channel has one consuming interface", roles=("terminal", "web", "cli"), status="boundary", expected="boundary", method="source-review", detail="Each adapter consumes its supplied Channel. Independent observers of one host require an explicit fan-out; sharing one queue does not provide broadcast delivery.", source="src/plugins/interfaces.jl"),
        (; id="adversarial-state-isolation", name="Adversarial shared-state isolation is unverified", roles=("kernel", "context", "journal"), status="untested", expected="untested", method="unverified", detail="Payloads must obey the immutable-snapshot contract. These checks do not establish isolation from plugins that mutate captured objects, globals, or external resources.", source="src/core.jl"),
        (; id="all-functional-influences", name="Exhaustive functional influence and substitution coverage is unverified", roles=("policy", "context", "provider", "authentication", "tools", "code", "files", "shell", "journal", "logging", "skills", "spawn", "usage", "limits", "configuration", "keybindings", "commands", "terminal", "web", "cli"), status="untested", expected="untested", method="unverified", detail="The executed scenarios cover specific contracts and combinations. Neither this report nor the callback replacement matrix proves every functional requirement independent under every valid implementation.", source="test/scenarios.jl"),
    )
    NamedTuple[inherited..., probes..., boundaries...]
end
