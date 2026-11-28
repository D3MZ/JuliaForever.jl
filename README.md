# JuliaForever5

[![CI](https://github.com/D3MZ/julia-forever-5/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/julia-forever-5/actions/workflows/ci.yml)

A pure history algebra, an effectful Julia iterator, and replaceable components. Julia 1.13+. [Components.jl](https://github.com/D3MZ/Components.jl) owns registration, dependency ordering, scoped resolution, replacement, and shutdown.

## History and actions

Let `H` be a tuple of committed events, `E` an ordered tuple of new events, and `A` an ordered tuple of actions.

```math
\begin{aligned}
\mathrm{appendhistory}(H,E) &= H \mathbin{\Vert} E \\
\pi &: H \longrightarrow A^* \\
\pi(H) = () &\implies \mathrm{done}
\end{aligned}
```

The implementation keeps these operations pure:

```julia
appendhistory(session::Session, events::Tuple{Vararg{Event}}) = Session(session.id, (session.history..., events...))

nextactions(session::Session) = nextactions(session.history)
nextactions(::Tuple{}) = ()
nextactions(history::Tuple) = nextactions(last(history))
nextactions(::UserMessage) = (Infer(),)
nextactions(event::ToolRequests) = (ExecuteTools(event.calls),)
nextactions(::ToolsCompleted) = (Infer(),)
nextactions(::FinalResponse) = ()
```

The empty tuple is the terminal action sequence. Each model response is an event; a tool batch produces one `ToolsCompleted` event containing results in request order. Custom policies may produce multiple actions, and the interpreter executes every action in tuple order.

`Session(id, history)` is immutable. Appending constructs a new tuple and preserves the existing prefix. Event payloads must be immutable values or snapshots owned by the plugin; Julia does not recursively freeze objects stored in a tuple.

## Execution

```math
\begin{aligned}
A_n &= \pi(H_n) \\
E_n &= \varepsilon(H_n,A_n) \\
H_{n+1} &= H_n \mathbin{\Vert} E_n \\
\mathrm{journal}(H_n,E_n) &\prec \mathrm{observe}(H_n,E_n) \prec \mathrm{yield}(H_{n+1})
\end{aligned}
```

`π` is pure. `ε` interprets effects. An interpreter maps a nonempty action tuple to a nonempty event tuple. An empty action tuple terminates by dispatch. The input event is committed before the first model request. Each subsequent batch is committed before the next policy decision. Actions within one batch receive the same input session; actions requiring earlier results belong in successive rounds.

```julia
struct AgentSpec{P,E,C}
    policy::P
    execute::E
    commit::C
end

advance(::Run, ::Session, ::Tuple{}) = nothing
advance(run::Run, session::Session, actions::Tuple{Action,Vararg{Action}}) = commitstep(run, session, run.agent.execute(session, actions))

function commitstep(run::Run, session::Session, events::Tuple{Event,Vararg{Event}})
    commit = Commit(run.id, session, events)
    next = restore(commit)
    run.agent.commit(commit)
    (next, next)
end
```

`Run` implements Julia's native iteration protocol. Both forms commit the same events:

```julia
for session in Run(agent, Session(:parent), UserMessage("Compute 20 + 22."))
    display(last(session.history))
end

completed = last(collect(Run(agent, Session(:another), UserMessage("Compute 6 × 7."))))
```

A `Run` is an execution recipe. Iterating it again executes it again. Stored `Commit` values are the replay source; `restore(commit)` only applies the pure append operation. `Run(agent, restored)` explicitly continues an existing history without appending an input.

## Components

The core has no provider selection, logging, storage, UI, queues, or plugin registry. The component adapter supplies three functions to `AgentSpec`:

```math
\mathrm{AgentSpec}(\pi,\varepsilon,\kappa)
```

| Contract | Callable | Dependencies |
|---|---|---|
| `Policy` | `session → actions` | None; pure |
| `Request` | `session → provider request` | None; pure |
| `Provider` | `request → event` | Plugin owned |
| `Tools` | `ToolCall → value` | Plugin owned |
| `Journal` | `Commit → result` | Plugin owned |
| `Observer` | `Commit → result` | Plugin owned |
| `Interpreter` | `(session, actions) → events` | Provider, Tools, Request |
| `Committer` | `Commit → result` | Journal, Observer |
| `AgentSpec` | Policy, execution, commit functions | Policy, Interpreter, Committer |

Contracts are aliases of one callable type, `Service{Role,F}`. A plugin can provide a function, a callable struct, or a native composition such as `respond ∘ last`. `components(...)` declares a default graph; all declarations use the same public `Components.Component` API. There is no separate lifecycle for built-in plugins.

```julia
using Components, JuliaForever5

records = Commit[]
runtime = Runtime()
register!(runtime, components(provider=history -> FinalResponse("Done."), tools=call -> error("Unknown tool: $(call.name)"), journal=commit -> push!(records, commit))...)

completed = last(collect(Run(runtime[AgentSpec], Session(:parent), UserMessage("Begin."))))

replacement = Component(:provider; provides=(Provider,)) do
    Provider(history -> FinalResponse("New provider.")), Returns(nothing)
end
replace!(runtime, replacement)

continued = last(collect(Run(runtime[AgentSpec], completed, UserMessage("Continue."))))
```

Replacing `Provider` rebuilds its dependent `Interpreter` and `AgentSpec`. Replacing `Observer` rebuilds `Committer` and `AgentSpec`. Neither operation replaces the journal or rewrites history. Resource-owning plugins return their own shutdown function instead of `Returns(nothing)`.

Resolve `runtime[AgentSpec]` after reconfiguration. Existing runs retain their injected services; replacement happens between runs. Component owners manage the lifetime of shared resources. Components.jl scopes allow independent profiles; `components(; scope=(:reviewer,), ...)` declares a complete scoped profile.

Load plugin types and methods at Julia's top level, then register their values. Registration supports value replacement; it is not a module reloader.

### Extension

A new action implements the existing interpretation function. A new event implements the existing policy function. The interpreter and iterator need no central switch.

```julia
struct Inspect <: Action end
struct Inspected <: Event end

JuliaForever5.execute(provider, tools, request, session::Session, ::Inspect) = Inspected()
JuliaForever5.nextactions(::Inspected) = (Infer(),)

inspectionpolicy(session) = inspectionpolicy(last(session.history))
inspectionpolicy(::UserMessage) = (Inspect(),)
inspectionpolicy(event::Event) = nextactions(event)
```

Supply `policy=inspectionpolicy`, or replace the `Policy` component. Request transforms compose with `∘`; action tuples specify execution order. Independent components may share dependencies. Independence in the dependency graph makes no claim about commutativity of external writes.

## Forks and replay

```math
\begin{aligned}
\mathrm{fork}((s,H),s',q) &= (s',q(H)),\quad s' \ne s \\
\mathrm{restore}(r,H,E) &= H \mathbin{\Vert} E
\end{aligned}
```

```julia
child = fork(completed, :child; select=identity)
task = Threads.@spawn last(collect(Run(runtime[AgentSpec], child, UserMessage("Review this context."); id=:review)))
result = fetch(task)

restored = restore(last(records))
close(runtime)
```

Agents and subagents use the same `Run` interface. A fork receives only its explicit selection; the parent history stays unchanged. Results are returned through Julia tasks and are never silently appended to another session. `select` must return a tuple preserving complete tool request/result groups and any provider continuation data needed by the chosen adapter.

Each `Commit` records the run ID, prior session including its ID and prefix, and the new event tuple. This intentionally small checkpoint journal format repeats prior prefixes. A journal plugin can instead persist an initial checkpoint and subsequent deltas; the core does not prescribe a file format. Journal and observer are separate services, so changing logging cannot change recorded conversation state.

Effects and storage failures propagate naturally. There is no implicit tool retry or rollback. A journal failure prevents observation and further execution; an observer failure occurs after the journal write. Reconstruct from the journal before explicitly deciding whether to continue. A side effect without a recorded result needs recovery semantics from its tool plugin.

## Run and validate

```sh
julia --project -e 'using Pkg; Pkg.instantiate(); Pkg.test()'
julia --project --threads=2 examples/demo.jl
julia --project --threads=2 examples/evidence.jl evidence/results.toml
```

The demo uses a deterministic provider that requests two tools, then replaces that provider and forks a separate run. This isolates harness behavior from credentials, network availability, and model variability. Protocol/network adapters plug into `Provider`; this repository does not yet bundle an authenticated model client or Tachikoma UI.

CI runs the integration suite and the same scenarios used for the evidence report. Chromium screenshots are generated from the actual recorded assertions and events, with source commit and CI run provenance. Passing runs on `main` publish logs, raw results, HTML, and screenshots to the [evidence branch](https://github.com/D3MZ/julia-forever-5/tree/evidence); failed runs retain diagnostic artifacts without replacing successful evidence.

[![Plugin composition execution evidence](https://raw.githubusercontent.com/D3MZ/julia-forever-5/evidence/composition.png)](https://github.com/D3MZ/julia-forever-5/tree/evidence)

The checks establish the documented composition contracts for the exercised implementations. Arbitrary plugin functions must still honor their type, purity, ordering, and resource contracts.

## Files

| File | Responsibility |
|---|---|
| `src/core.jl` | Immutable values, history append, policy, fork, restoration |
| `src/run.jl` | Native iterator and effect/commit boundary |
| `src/components.jl` | Service contracts and dependency declarations |
| `test/scenarios.jl` | Executable integration scenarios and evidence |
| `test/runtests.jl` | Contract and failure checks |
| `examples/demo.jl` | Provider/tool execution, replacement, and fork |
| `examples/evidence.jl` | Records observed scenario results |
| `scripts/render_evidence.py` | Browser screenshots of recorded results |
| `.github/workflows/ci.yml` | Validation and evidence publication |

References: [Julia iteration interface](https://docs.julialang.org/en/v1/manual/interfaces/#Iteration), [function composition](https://docs.julialang.org/en/v1/manual/functions/#Function-composition-and-piping), [Components.jl source](https://github.com/D3MZ/Components.jl/blob/022290d74adf752b66a9d96e4397bf4ea10af156/src/Components.jl).
