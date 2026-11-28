# Julia Forever

[![CI](https://github.com/D3MZ/julia-forever-5/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/julia-forever-5/actions/workflows/ci.yml)

A Julia agent harness with a pure history algebra, native threaded runs, and twenty independent base plugin slots. Terminal, CLI, and web entry points use the same sessions, tools, providers, and spawning API. Julia 1.13+.

## Axiomatic design

A plugin is a function over its own input values. The profile is their product:

```math
\begin{aligned}
P &= \prod_{i=1}^{20} P_i, & f_i &: X_i \to Y_i \\
\mathrm{replace}_j(P,g)_i &= \begin{cases}g&i=j\\P_i&i\ne j\end{cases} \\
D_{ij} &= [\mathrm{owner}(FR_i)=P_j], & D &= I_{20}
\end{aligned}
```

The FRs below describe independently replaceable implementation choices with the shared kernel and event contracts fixed. Every base Components declaration has `requires=()`. Plugins receive ordinary values; none receives the registry or calls another plugin.

| # | Functional requirement | Plugin / design parameter | Implemented behavior |
|---:|---|---|---|
| 1 | Choose the next action sequence | `policy` | Event dispatch to an ordered action tuple |
| 2 | Choose the model's context | `context` | Stable history prefix, instruction assembly, explicit compaction |
| 3 | Encode and stream the selected model protocol | `provider` | OpenAI Chat, Responses, Anthropic Messages, Gemini; native continuation |
| 4 | Supply credentials | `authentication` | Environment variables or injected tokens; protocol-specific headers |
| 5 | Resolve a named tool to an operation | `tools` | Tool schemas and pure invocation plans; extensible catalog |
| 6 | Evaluate Julia in a session workspace | `code` | Persistent modules with a separate lock per session |
| 7 | Operate on workspace files | `files` | Read, write, list, and text search |
| 8 | Execute a workspace command | `shell` | Native `Cmd` execution and captured output |
| 9 | Store and recover committed state | `journal` | Append-only disk checkpoints or memory records |
| 10 | Project diagnostic events | `logging` | Julia logging, separate from conversation storage |
| 11 | Discover instruction resources | `skills` | `SKILL.md` discovery and explicit selection |
| 12 | Specify independent child work | `spawn` | Explicit history selection, child requests, explicit result retrieval |
| 13 | Project model usage | `usage` | Reported input/output/cache/reasoning tokens; supplied-price cost calculation |
| 14 | Restrict further execution | `limits` | Configured turn and reported-token limits |
| 15 | Resolve configuration | `configuration` | Defaults, TOML profiles, explicit overrides |
| 16 | Resolve key mappings | `keybindings` | Finite-map overrides into semantic input actions |
| 17 | Parse user commands | `commands` | Session, model, skills, compaction, cancellation, and settings commands |
| 18 | Present an interactive terminal | `terminal` | Tachikoma, streaming, scrollback, session switching, command completion |
| 19 | Present a web/JSON interface | `web` | Local HTTP UI, immediate submission, streamed-event polling |
| 20 | Present a line-oriented interface | `cli` | Input iteration and threaded output consumers |

### Measured replacement influence

CI registers the actual components, replaces each one, and records which registered callback values changed:

```math
R_{ij}=[P_i^{\mathrm{after\ replace}_j}\ne P_i^{\mathrm{before\ replace}_j}]
```

![Measured component replacement influence](https://raw.githubusercontent.com/D3MZ/julia-forever-5/evidence/axiomatic.svg)

The image is generated from the replacement measurements in `results.toml`. Off-diagonal cells must be zero. The tests also inspect every declaration's empty dependency set and exercise unrelated operations after replacement. This measures replacement isolation. Answer content still depends on the supplied context, model, and tool results; that dataflow is implemented by the shared kernel.

Pure profile replacement uses Julia directly:

```julia
updated = merge(plugins, (; provider=myprovider))
agent = AgentSpec(updated, settings)
```

Dynamic registration uses the existing Components API, with no derived interpreter/committer/agent components:

```julia
runtime = Components.Runtime()
Components.register!(runtime, components(plugins)...)
resolved = pluginvalues(runtime, keys(plugins))
agent = AgentSpec(resolved, settings)
```

`Service{:provider}`, `Service{:journal}`, and the other role types only identify callable slots. A run captures a profile value. Replacing a slot changes future runs; existing runs retain their profile.

## Pure state

```math
\begin{aligned}
H' &= H\mathbin{\Vert}E \\
\pi &: H\to A^* \\
\pi(\mathrm{UserMessage}) &= (\mathrm{Infer},) \\
\pi(\mathrm{ToolRequests}(C)) &= (\mathrm{ExecuteTools}(C),) \\
\pi(\mathrm{ToolsCompleted}) &= (\mathrm{Infer},) \\
\pi(\mathrm{FinalResponse}) &= ()
\end{aligned}
```

The corresponding core functions are:

```julia
appendhistory(session::Session, events::Tuple{Vararg{Event}}) = Session(session.id, (session.history..., events...))
fork(session::Session, id::Symbol; select=identity) = Session(id, select(session.history))
compact(session::Session, summary) = appendhistory(session, (ContextChanged(summary),))
restore(commit::Commit) = appendhistory(commit.previous, commit.events)
```

Sessions and event tuples are immutable values. Payloads are immutable snapshots by contract. Forking selects context explicitly; it does not mutate the parent. Compaction appends a context event while retaining the complete original journal.

The context projection is ordinary function composition:

```julia
contextmap(event::Event) = history -> (history..., event)
contextmap(event::ContextChanged) = Returns((UserMessage(event.content),))
contexthistory(history::Tuple) = ∘(reverse(map(contextmap, history))..., identity)(())
```

The runtime interprets actions, appends returned events, writes the journal, and publishes notices. Provider deltas are transient notices; complete responses and tool results are committed events. `restore` never re-executes a model or tool.

## Native swarm execution

```julia
parent = Session(:parent)
child = fork(parent, :child; select=identity)

handles = swarm(agent, (
    first=(session=parent, input=UserMessage("Inspect the implementation."), id=:inspect),
    second=(session=child, input=UserMessage("Review the mathematical contracts."), id=:review),
))
```

`spawnrun` and `swarm` return handles immediately. Each handle owns a `Task`, a `Channel{Notice}(Inf)`, and a cancellation signal. Every run and tool task is created with `Threads.@spawn`; the harness has no `@async` calls.

```julia
tasks = map(action.calls) do call
    Threads.@spawn ToolResult(call.id, perform(run, session, run.agent.plugins.tools((; catalog=run.agent.settings.tools, call))))
end
ToolsCompleted(fetch.(tasks))
```

Tool execution can overlap; results retain request order. Actions that need previous results belong in subsequent rounds. `fetch(handle)` explicitly waits for that result in the calling task. Waiting for one run does not stop other runs or the UI. Submissions to the same session queue through its previous handle so both turns append to one history.

The shared kernel schedules child requests returned by the `spawn` plugin. Children start with empty history by default; `through` explicitly selects an inherited prefix. Child results enter a parent only through an explicit `agentresult` call. Parent and child use the same API. Their notices can share a UI observer without sharing conversations.

```julia
handle = spawnrun(agent, session, UserMessage("Work on this."))
stop!(handle)
```

Cancellation is cooperative at action boundaries. Child controls include the parent's signal. UI event channels do not impose finite-buffer backpressure on inference. The terminal stays in the interactive thread pool; start Julia with `--threads=auto,1`.

## Run the harness

```sh
julia --project -e 'using Pkg; Pkg.instantiate()'
export OPENAI_API_KEY='YOUR_API_KEY'
export JULIAFOREVER_MODEL='YOUR_MODEL_ID'
julia --project --threads=auto,1 bin/juliaforever.jl
```

Select `JULIAFOREVER_PROTOCOL=chat`, `responses`, `anthropic`, or `gemini`. Endpoints are API roots, such as `https://api.openai.com/v1`. OpenAI-compatible services use the `chat` protocol with a different endpoint and credential source.

A TOML profile is provided in [`examples/profile.toml`](examples/profile.toml):

```julia
agent = configuredagent("examples/profile.toml")
host = Host(agent)
bindings = agent.plugins.keybindings(agent.settings.keys)
agent.plugins.terminal(text -> submit(host, text), activesession(host); bindings, events=host.events)
```

Other entry points:

```julia
agent.plugins.cli(text -> submit(host, text))
server = agent.plugins.web(text -> submit(host, text); host="127.0.0.1", port=8080)
```

The CLI task and HTTP server return without waiting for an agent response. The terminal can display child sessions after their parent has completed.

| Command | Operation |
|---|---|
| `/new NAME` | Start a separate session |
| `/switch NAME` | Select an existing session |
| `/fork NAME [THROUGH]` | Select an explicit prefix into a new session |
| `/resume NAME` | Restore currently committed history; an active run continues |
| `/model ID` | Set the model for subsequent runs |
| `/skills NAMES` | Select discovered instruction resources |
| `/agents` | Show task completion states |
| `/cancel` | Stop further actions in the selected session's active and queued runs, including their children |
| `/compact SUMMARY` | Append an explicit context summary; retain the original journal |
| `/settings` | Show model configuration |
| `/help`, `/quit` | Commands and application exit |

Enter submits. Tab switches sessions. Page Up/Down and Home/End navigate scrollback. Ctrl+X requests cancellation. Key mappings are ordinary data overrides.

The supplied tools are `read`, `write`, `list`, `search`, `shell`, `julia`, `spawn`, `agentresult`, and `agents`. Code workspaces are session-local and live in the current Julia process. Julia's native world-age and parallel top-level-definition rules still apply to evaluated definitions.

## Add or replace a capability

A tool declares a pure invocation plan; the corresponding plugin interprets its own arguments:

```julia
double = ToolSpec(:double, "Double a number.", (type="object", properties=(value=(type="number",),), required=("value",)), arguments -> Invocation{:arithmetic}(:double, arguments))
plugins = merge(baseplugins(), (; arithmetic=request -> 2 * request.arguments.value))
settings = merge(defaultsettings(), (; tools=merge(basetools(), (; double))))
agent = AgentSpec(plugins, settings)
```

The kernel routes `Invocation{:arithmetic}` to that slot. Neither tool resolution nor the arithmetic plugin receives a peer service. Existing plugins need no edits. Providers follow the same pattern: `(request, emit) → completed event`, with `emit(StreamDelta(...))` for incremental output.

## Persistence and observation

`Journal(directory)` appends serialized `Commit` checkpoints to one file per session. `MemoryJournal()` uses the same callable contract. Checkpoints include the prior prefix and new events, keeping restoration to the pure append formula. Native provider blocks remain in the history, including opaque reasoning and continuation data.

Logging consumes notices independently. Skills are instruction resources loaded from selected `SKILL.md` files. Usage uses provider-reported counts; cost is computed only when prices are supplied. No price or token estimates are invented.

Functions assume valid inputs. There is no custom error-handling, retry, or rollback layer.

## Validation and screenshots

```sh
julia --project --threads=4,1 -e 'using Pkg; Pkg.test()'
julia --project --threads=4,1 examples/demo.jl
julia --project --threads=4,1 examples/evidence.jl evidence/results.toml
```

Tests exercise real plugin execution, file/shell/Julia tools, disk restoration, skill loading, protocol continuation, local HTTP/SSE streaming, actual Tachikoma rendering, web requests, and gated concurrent runs. The gates demonstrate that a fast peer finishes while another provider remains suspended, without timing thresholds. Provider fixtures and localhost servers make CI independent of paid credentials.

CI publishes logs, raw measurements, the replacement matrix, a native Tachikoma render, and screenshots to the [evidence branch](https://github.com/D3MZ/julia-forever-5/tree/evidence). The source commit and workflow run are recorded with each result.

![Actual Tachikoma rendering from the executed tool scenario](https://raw.githubusercontent.com/D3MZ/julia-forever-5/evidence/terminal.png)

[Composition report](https://github.com/D3MZ/julia-forever-5/blob/evidence/composition.png) · [Raw measurements](https://github.com/D3MZ/julia-forever-5/blob/evidence/results.toml) · [Test log](https://github.com/D3MZ/julia-forever-5/blob/evidence/tests.txt)

## Source layout

| File | Responsibility |
|---|---|
| `src/core.jl` | Shared immutable protocol and pure history functions |
| `src/run.jl` | Native task scheduling and effect interpretation |
| `src/components.jl` | Independent callable slot registration |
| `src/plugins/context.jl` | Context, spawn plans, usage, limits |
| `src/plugins/tools.jl` | Catalog, filesystem, shell, Julia workspaces |
| `src/plugins/storage.jl` | Journals, logging, skills, configuration |
| `src/plugins/providers.jl` | Four protocol codecs, credentials, SSE transport |
| `src/plugins/interfaces.jl` | Pure views and commands; Tachikoma, CLI, HTTP adapters |
| `src/defaults.jl` | Complete base profile |
| `src/host.jl` | Session selection and command dispatch |

References: [MIT Axiomatic Design](https://web.mit.edu/axiom/www/introduction.shtml), [Julia thread pools and task migration](https://docs.julialang.org/en/v1/manual/multi-threading/), [Threads.@spawn](https://docs.julialang.org/en/v1/base/multi-threading/#Base.Threads.@spawn), [Channels and binding](https://docs.julialang.org/en/v1/base/parallel/#Base.Channel), [Tachikoma](https://github.com/kahliburke/Tachikoma.jl), [HTTP client/SSE](https://juliaweb.github.io/HTTP.jl/stable/api/client/).
