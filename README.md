# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)

A Julia agent harness with a pure history algebra, native threaded runs, and twenty independent base plugin slots. Terminal, CLI, and web entry points use the same sessions, tools, providers, and spawning API. Requires Julia 1.14.0-beta2 or later in the 1.x series, as required by [Cordis.jl](https://github.com/D3MZ/Cordis.jl).

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)

## Harness performance

Versions are resolved at each benchmark run; measurements come from the same machine and protocol. Initial release check: 2026-11-28. The Julia Forever entry is the compiled application, not a Julia source invocation or the launcher executable alone.

<!-- harness-benchmark:start -->
| Agent | Version | On-disk payload | Cold start | Cold-start RSS | First TUI paint | Session RSS |
|---|---|---:|---:|---:|---:|---:|
| **Julia Forever** | 0.1.0 | 322.60 MiB | 495.71 ms | 390.70 MiB | 1,973.67 ms | 440.27 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | 1.7.0 | 242.12 MiB | 244.62 ms | 104.38 MiB | 487.51 ms | 136.60 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | 0.2.2-rc.5 / TUI 0.20.2 | 1,149.31 MiB | 89.78 ms | 67.29 MiB | — | — |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | 2.1.334 | 397.83 MiB | 10.64 ms | 34.45 MiB | — | — |
| [Codex](https://www.npmjs.com/package/@openai/codex) | 0.173.0 | 477.89 MiB | 6.04 ms | 30.54 MiB | — | — |

Measured source: [`36a2373d939a`](https://github.com/D3MZ/JuliaForever.jl/commit/36a2373d939a347da5873ed74f407c016f8d7561). [Raw trials, setup logs and terminal screens](https://github.com/D3MZ/JuliaForever.jl/actions/runs/46959866851).

Unavailable measurements (see logs): DSH, Claude Code, Codex.
<!-- harness-benchmark:end -->

— = not yet measured. ¹ DSH's official distribution has no bundled TUI. Benchmark the separately versioned [DSH TUI](https://github.com/ccch1mneyyy/dsh-TUI) when compatible; otherwise report unavailable TUI measurements.

Build the full application using [PackageCompiler's application API](https://julialang.github.io/PackageCompiler.jl/stable/apps.html), a non-incremental app sysimage, native CPU targeting for the benchmark host, and [Julia 1.13 sysimage compression](https://julialang.github.io/PackageCompiler.jl/stable/refs.html). Include the complete installed runtime and support libraries in the payload. Report compressed archive size separately; neither a compressed archive nor the small launcher is the installed application.

Cold start measures a fresh process executing `--version` (warm filesystem cache), including maximum RSS. First TUI paint is measured from process launch to the first visible ready screen in a 120×36 PTY. Session RSS is the idle process-tree RSS after the screen is ready, not an onboarding screen or a model request. Record raw trials, exact installed versions, OS, CPU, runtime versions, and source commit; report medians. No cross-machine or inferred timings.

[Benchmark implementation and build instructions](scripts/benchmark/README.md) · [Benchmark workflow and raw results](https://github.com/D3MZ/julia-forever-5/actions/workflows/benchmark.yml).

## Plugin contracts and replacement isolation

A plugin is a function over its own input values. The profile is their product:

```math
\begin{aligned}
P &= \prod_{i=1}^{20} P_i, & f_i &: X_i \to Y_i \\
\mathrm{replace}_j(P,g)_i &= \begin{cases}g&i=j\\P_i&i\ne j\end{cases}
\end{aligned}
```

The FRs below describe independently replaceable implementation choices with the shared kernel and event contracts fixed. Each base Cordis component publishes one named callback and declares no dependencies. Plugins receive ordinary values; none receives the registry or calls another plugin.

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
| 10 | Project diagnostic events | `logging` | Julia logger or a local structured run timeline, separate from conversation storage |
| 11 | Discover instruction resources | `skills` | `SKILL.md` discovery and explicit selection |
| 12 | Specify independent child work | `spawn` | Explicit history selection, child requests, explicit result retrieval |
| 13 | Project model usage | `usage` | Reported input/output/cache/reasoning tokens; supplied-price cost calculation |
| 14 | Restrict further execution | `limits` | Configured turn and reported-token limits |
| 15 | Resolve configuration | `configuration` | Recursive defaults/profile/override composition; final protocol defaults |
| 16 | Resolve key mappings | `keybindings` | Finite-map overrides into semantic input actions |
| 17 | Parse user commands | `commands` | Session, model, skills, compaction, cancellation, and settings commands |
| 18 | Present an interactive terminal | `terminal` | Tachikoma, streaming, scrollback, session switching, command completion |
| 19 | Present a web/JSON interface | `web` | Local HTTP UI, immediate submission, host event feed including children |
| 20 | Present a line-oriented interface | `cli` | Input iteration and threaded observation through child completion |

### Diagnose a run

`jf` writes a local timeline to `.juliaforever/events.jsonl` in the launch directory. `tail -n 40 .juliaforever/events.jsonl` shows recent run, model, tool and terminal-display activity. Each line carries a Unix timestamp, process ID, session and run ID. A `provider_started` or `tool_started` with no corresponding result shows where progress stopped; `run_waiting` identifies the predecessor, and `run_failed`, `cancel_requested` and `cancel_ignored` distinguish failure from cancellation.

The log contains model names, tool names and call IDs, elapsed times, shell exit codes, and exception types with stack locations. Tool call IDs link back to the saved requests in `.juliaforever/<session>.jls`, but the timeline does not copy prompts, command arguments, tool output, credentials, or response text. The file is created with owner-only permissions. A nonzero shell exit is returned to the model with its output and exit code so it can decide what to do next.

### Measured replacement influence

The archived replacement measurements registered the actual components, replaced each one, and recorded which registered callback values changed:

```math
R_{ij}=[P_i^{\mathrm{after\ replace}_j}\ne P_i^{\mathrm{before\ replace}_j}]
```

![Measured component replacement influence](https://raw.githubusercontent.com/D3MZ/julia-forever-5/evidence/axiomatic.svg)

The image comes from the archived measurements in `results.toml`. The probe installed a marker callback in each slot, recorded callback identity, restored the original, and executed the restored profile. It measured registration and replacement isolation, not arbitrary replacements' behavior.

An Axiomatic Design matrix describes which design parameters affect functional requirements. Assigning one owner to each requirement does not measure that influence. The replacement matrix above is a narrower implementation measurement; neither a diagonal identity matrix nor an empty `requires` tuple proves information hiding, behavioral substitution, or resource isolation.

### Behavioral contract audit

![Behavioral contract audit](https://raw.githubusercontent.com/D3MZ/julia-forever-5/evidence/contracts.svg)

Rows describe specific contract probes or reviewed limits; columns identify the participating plugin roles, kernel, and Cordis runtime. A row's result applies to that interaction, not to each column as a separate cause. There is no diagonal target: intended dataflow can cross several roles while preserving their contracts.

| Cell | Meaning |
|---|---|
| **P — passed probe** | The named executed scenario preserved its asserted contract. |
| **F — reproduced gap** | The named executed scenario exposed a known missing behavior. |
| **L — documented limit** | The row identifies an explicitly scoped limitation, with execution or source-review evidence. |
| **? — not verified** | No verification of this claim is provided. |
| **· — not assessed** | This row makes no contract assertion for this role; the cell is not proof of isolation. |

Each archived record in `results.toml` includes its observed and expected status, participants, evidence method, and detail. The audit covered coherent profile acquisition, active and queued run replacement, stopped-child result retrieval, effective shortcut presentation, and command discovery. Its passing probes cover their stated cases, not all implementations, schedules, or inputs. The report is historical and is no longer a CI gate. [Detailed report](https://github.com/D3MZ/julia-forever-5/blob/evidence/contracts.md) · [Raw observations](https://github.com/D3MZ/julia-forever-5/blob/evidence/results.toml).

Pure profile replacement uses Julia directly:

```julia
updated = merge(plugins, (; provider=myprovider))
agent = AgentSpec(updated, settings)
```

Every host owns one Cordis-backed registry. Register, replace, or retire callbacks there, whether the host is serving the terminal, CLI, or web interface:

```julia
host = Host(AgentSpec(plugins, settings))
updateplugins!(host.registry, (; provider=myprovider))
profile = pluginprofile(host.registry)
```

`Cordis.reconcile!` applies callback additions, replacements, and removals. Julia Forever serializes each update and publishes one immutable callback profile per successful change. New submissions capture that profile; running and already-queued runs retain theirs. Children inherit the spawning run’s profile. `install!(host, agent)` replaces both callbacks and settings. An embedded standalone run can use an explicit `AgentSpec` without a host.

Captured callbacks are not resource leases. Retiring a role withdraws its publication but does not stop an active terminal/server, drain its readers, or migrate its private resources.

```math
P_r=P_{\mathrm{caller}}(t_{\mathrm{submit}}),\qquad
\mathrm{install}(\mathrm{host},P'):\ P_{\mathrm{host}}\gets P'
```

New method definitions enter at Julia's native `invokelatest` boundaries for run startup and host commands. The rest of the run uses ordinary calls within that world age.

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

The protocol plugin defines these history functions:

```julia
fork(session::Session, id::Symbol; select=identity) = Session(id, select(session.history))
compact(session::Session, summary) = appendhistory(session, (ContextChanged(summary),))
restore(commit::Commit) = appendhistory(commit.previous, commit.events)
```

Sessions and event tuples are immutable values. `appendhistory` joins the old and new events in a local buffer before returning a tuple, avoiding a compiled tuple splat for every turn. Payloads are immutable snapshots by contract. Forking selects context explicitly; it does not mutate the parent. Compaction appends a context event while retaining the complete original journal.

The context projection has the semantics of ordinary function composition:

```julia
contextmap(event::Event) = history -> (history..., event)
contextmap(event::ContextChanged) = Returns((UserMessage(event.content),))
contexthistory(history::Tuple) = ∘(reverse(map(contextmap, history))..., identity)(())
```

The implementation reduces events in chronological order using a local buffer, returning an immutable tuple. It avoids compiling a different composed function as conversation history grows.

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

Every root and child publishes the same `:started` notice containing its handle. A native `Base.Event` releases execution after registration. The host therefore owns the handle, selected initial history, and session queue before the first commit:

```math
\mathrm{register}(r)\prec\mathrm{execute}(r),\qquad
\mathrm{source}(r_{s,k+1})=\mathrm{result}(r_{s,k})
```

The ordering applies per session. Selecting a running child, submitting another turn, inspecting `/agents`, and cancelling it use the same host operations as a root agent.

Session IDs and explicitly supplied run IDs identify unique work in a host. The `spawn` tool's `name` supplies both IDs; ordinary host submissions generate fresh run IDs.

```julia
tasks = map(action.calls) do call
    Threads.@spawn ToolResult(call.id, perform(run, session, run.agent.plugins.tools((; catalog=run.agent.settings.tools, call))))
end
ToolsCompleted(fetch.(tasks))
```

Tool execution can overlap; results retain request order. Actions that need previous results belong in subsequent rounds. `fetch(handle)` explicitly waits for that result in the calling task. Waiting for one run does not stop other runs or the UI. Submissions to the same session queue through its previous handle so both turns append to one history.

The shared kernel schedules child requests returned by the `spawn` plugin. Children start with empty history by default; `through` explicitly selects an inherited prefix. Child results enter a parent only through an explicit `agentresult` call, including a later turn in the same parent session. Same-session continuations retain the child handle registry. Their notices can share a UI observer without sharing conversations.

For a child ending in `FinalResponse`, `agentresult` returns `(; session, response)`. A child ending without a final response returns `(; session, response=nothing, status=:stopped, history)`, retaining its complete committed history. This covers cooperative cancellation during tool execution, limits, empty histories, and custom policies without treating a tool result or user message as an assistant response.

```julia
handle = spawnrun(agent, session, UserMessage("Work on this."))
stop!(handle)
```

Cancellation is cooperative at action boundaries. Child controls include the parent's signal. UI event channels do not impose finite-buffer backpressure on inference. The terminal stays in the interactive thread pool; start Julia with `--threads=auto,1`.

## Run the harness

Install the compiled app from a committed checkout with Julia 1.14.0-beta2 and a C compiler:

```sh
scripts/install-jf    # compiles HEAD, then installs ~/.local/bin/jf
jf --settings
jf
```

Install the optional local Git hooks with `git config --local core.hooksPath scripts/git-hooks`. Commits and merges on `main` then run the same install command. It builds the committed tree, not uncommitted edits, and only switches `jf` after compilation and launcher checks succeed. A failure leaves the commit and the last installed app intact; the hook prints the build log path. The installer does not overwrite an unrelated launcher. Set `git config --local jf.binDir /path/on/PATH` to choose a different bin directory. Builds and logs are kept under `${XDG_DATA_HOME:-$HOME/.local/share}/jf`; keep or delete unused releases as needed.

Run **`jf web`** to start the browser UI at **[http://127.0.0.1:8080](http://127.0.0.1:8080)**. It listens only on this machine and uses the same sign-in, model settings, and working directory as `jf`. Browser sessions run separately from the terminal and are saved under `.juliaforever/web/`. Use `jf web PORT` to choose another port, or press Ctrl+C in the server terminal to stop it.

The app defaults to **(openai sub) gpt-6.2-sol • max** for Regular work and **gpt-6-luna • low** for Fast summaries. Run **`jf login`** and open the printed URL to sign in with your ChatGPT subscription. Sign in once even if you already use Pi: `jf` gets its own grant, stores it in `${XDG_STATE_HOME:-$HOME/.local/state}/jf/chatgpt.toml`, and refreshes it without reading or modifying Pi's credentials. The browser must be able to reach `127.0.0.1:1455` on the machine running `jf`. Use `jf logout` to remove just the local `jf` grant.

The Pi SDK bridge is retired. Login and inference both run in Julia; no Pi install, Node.js, or `JF_PI_SDK` is needed. The existing `jf login` grant still works, and subscription inference never falls back to an API key.

Use `/model ID` and `/thinking LEVEL` for the Regular model, `/fastmodel ID` and `/fastthinking LEVEL` for the Fast model, and `/settings` to see both. The two slots are saved independently per protocol; skill selection is shared. Preferences live in `${XDG_CONFIG_HOME:-$HOME/.config}/jf/preferences.toml` (override with `JF_CONFIG`), separate from builds, sessions, and credentials. `JULIAFOREVER_FAST_MODEL` and `JULIAFOREVER_FAST_THINKING` override the Fast slot for a launch without changing preferences.

The terminal follows JF3’s compact Tachikoma layout: one header, a prompt divider, and one collapsed activity card per turn with tool calls. The card shows the latest available tool label, call count, and elapsed time from the first tool request until the run ends. **Ctrl+O** expands or collapses all activity. Click the group to see individual calls, then click a call for input and output. Restored turns still group their calls but have no recorded timer.

The prompt divider shows the current run's status and how many runs are waiting in that session (e.g. `Running · 1 queued`). Follow-ups run in submission order.

The footer shows session token totals and a Pi-style dollar estimate when prices are known. For subscription models this is the API-equivalent cost of the recorded replies, not a subscription charge.

Click to expand a card or open an HTTP(S) Markdown link; drag across the transcript to select text without activating anything. **Ctrl+X** copies the selection, or the last assistant reply if nothing is selected. **F2** switches to terminal-native mouse handling if you prefer it. **PgUp / PgDn** scroll the transcript in either mode.

See the [Tachikoma architecture audit](evidence/tachikoma-architecture/README.md) for input routing, frame timings, and a recording.

The Fast model labels calls in the background, using a bounded excerpt of the tool arguments through the same provider and login; it never executes tools or blocks the Regular model. Use `/fastmodel off` for local labels and no background model requests. Fast is off by default for API-key protocols.

Press **F1** or enter **`/hotkeys`** in `jf` to see its current shortcut list. The terminal uses Pi-style defaults for the features it supports:

| Shortcut | Action |
| --- | --- |
| Enter / Shift+Enter (or Ctrl+J) | Send / insert a newline |
| Esc | Clear selection, close hotkey help, or stop the selected run at its next action boundary |
| Ctrl+C / Ctrl+D | Clear the draft (twice quickly to exit) / delete forward or exit on an empty draft |
| Tab / Shift+Tab | Complete a slash command (e.g. `/se` → `/settings`; next session if empty) / cycle thinking effort |
| Ctrl+L / Ctrl+X | Start `/model ID` on an empty draft / copy the selection or last assistant reply |
| Ctrl+O | Expand or collapse tool calls |
| F2 | Toggle mouse controls / native text selection |
| Ctrl+G / Ctrl+T | Dictation when Codex is available / live voice when an OpenAI API key is set |
| Up / Down | Move in a multiline draft; browse sent prompts at its edges |
| PgUp / PgDn, Ctrl+Home / Ctrl+End | Scroll the transcript, jump to the top or resume following output |
| Alt+PgUp / Alt+PgDn | Previous / next session without changing the draft |

On macOS with Ghostty's default bindings, **⌘←/→** moves to the start/end of the line, **⌘⌫** deletes to its start, and **⌥←/→** moves by word. Ghostty still owns **⌘C/⌘V**, window, tab and split shortcuts; copied text can be pasted into `jf` without submitting it. Hold **Shift** before starting a drag to use Ghostty’s native selection and **⌘C** without switching with **F2**. No Ghostty config changes are required.

To run from source instead:

```sh
juliaup add 1.14.0-beta2
julia +1.14.0-beta2 --project -e 'using Pkg; Pkg.instantiate()'
julia +1.14.0-beta2 --project --threads=auto,1 bin/juliaforever.jl
# Append 'web' to the last command for the browser UI.
```

### Provider and media profiles

Set `JULIAFOREVER_PROTOCOL` and `JULIAFOREVER_MODEL`, or put them in the preferences file as `[model] protocol` and `model`.

| Protocol | Inference | Credential |
| --- | --- | --- |
| `chatgpt` (default) | OpenAI Responses, billed to the ChatGPT subscription | `jf login` |
| `openai` | OpenAI Responses API | `OPENAI_API_KEY` |
| `openrouter` | OpenRouter Responses API; use a provider-qualified model ID such as `openai/gpt-4o-mini` | `OPENROUTER_API_KEY` |
| `codex` | Codex Responses, with media enabled by default | `codex login` with ChatGPT |

`jf` detects the Codex CLI on `PATH` and enables images and dictation without changing the inference provider. These tools use `codex login` with ChatGPT when invoked. Override detection with `JULIAFOREVER_CODEX=0` or `1`, or set `[codex] enabled = false` or `true` in your profile. Dictation and live voice require FFmpeg (plus FFplay for live voice).

- **Images:** ask the agent to generate an image. The Codex tool saves a PNG in the session's `images/` directory, returns its path, and previews it inline in the terminal when FFmpeg is available.
- **Dictation:** **Ctrl+G** or `/dictate` shows the recorder and a live spectrum. **Enter** transcribes through Codex and sends the result as a prompt; **Esc** discards the recording.
- **Live voice:** **Ctrl+T** or `/voice` opens a separate audio conversation; **Esc** stops it. It also needs an OpenAI API key with Realtime access: the Codex subscription credential does not authorize Realtime. Use headphones to avoid microphone feedback. Live voice doesn't modify the text chat's history.

For embedding, `openaiprofile(; subscription=true)`, `openrouterprofile()`, and `codexprofile()` are configuration layers. For example, `overrides=merge(openrouterprofile(), codexprofile(; inference=false))` selects OpenRouter and explicitly enables Codex images and dictation. Existing custom protocol configurations continue to use the lower-level provider adapter.

A TOML profile is provided in [`examples/profile.toml`](examples/profile.toml):

```julia
agent = configuredagent("examples/profile.toml")
host = Host(agent)
bindings = agent.plugins.keybindings(agent.settings.keys)
agent.plugins.terminal(Base.Fix1(submit, host), activesession(host); bindings, events=host.events)
```

Other entry points:

```julia
agent.plugins.cli(text -> submit(host, text); events=host.events)
server = serveweb(host; host="127.0.0.1", port=8080)
```

The CLI task and HTTP server return without waiting for an agent response. Each adapter can observe the host stream, including children that finish after their parent. `serveweb(host)` owns an independent host subscription. Other simultaneous adapters can use `events=subscribe(host)`; `unsubscribe!(host, events)` detaches a reader. The legacy `host.events` channel remains available to its original consumer, and each interface can also operate with its submitted handles' local streams.

At CLI input completion, the output task waits for the lifecycle relation below, after printing each finished notice. A native condition suspends the waiting task:

```math
(\mathrm{submitted}\cup\mathrm{started})\subseteq\mathrm{finished}.
```

The web interface exposes `/events/<cursor>` for host-wide observation and `/runs/<id>` for a single run. The browser receives Julia-rendered fragments from `/view` and condition-based long polling at `/view/<cursor>`, with a replay cursor for reconnects. Its selected session uses the same `/switch` and `/cancel` commands, with an explicit session target so another interface cannot redirect its submission.

### Web component

```sh
julia --project --threads=auto,1 examples/web.jl
```

Open `http://127.0.0.1:8080`. The web component uses the terminal's dark plum, pink, cyan, and violet palette, with a conversation rail, streaming transcript, code blocks, anchored composer, command palette, and mobile navigation. Enter submits; Shift+Enter inserts a newline; Ctrl/Cmd+K opens commands. Tool details expand on demand.

Julia owns the page, conversation rendering, Markdown, session projections, component discovery, search, and command presentation. [HypertextLiteral.jl](https://github.com/JuliaPluto/HypertextLiteral.jl) provides escaped HTML composition; Julia's `Markdown` standard library parses messages. The renderer loads when the default web component starts. A small JavaScript bridge handles browser input, focus, clipboard access, and applying the rendered fragments; there is no frontend build or JavaScript application framework.

**Components** reads the host’s Cordis-backed registry. Search matches names, roles, descriptions, and categories. Optional components can be disabled and restored; required contracts show a disabled switch and its reason. Changes apply to new runs and future interface launches. Existing runs retain the profile captured at submission. A browser reload reads the confirmed host state; this does not imply persistence across Julia process restarts.

The host owns `ComponentController`; the web adapter receives snapshot, catalogue, and control callbacks. The adapter never receives the registry or invokes a peer plugin. A newly registered role appears without editing or rebuilding the frontend. Optional metadata supplies its display name, description, category, and advertised tool names. [API, component contracts, and design references](docs/web.md).

![Web conversation from the actual Julia host](https://raw.githubusercontent.com/D3MZ/julia-forever-5/evidence/web/desktop-chat.png)

[Component catalogue](https://github.com/D3MZ/julia-forever-5/blob/evidence/web/components.png) · [Disabled component](https://github.com/D3MZ/julia-forever-5/blob/evidence/web/components-filtered.png) · [Live registration](https://github.com/D3MZ/julia-forever-5/blob/evidence/web/components-discovered.png) · [Mobile conversation](https://github.com/D3MZ/julia-forever-5/blob/evidence/web/mobile-chat.png) · [All web evidence](https://github.com/D3MZ/julia-forever-5/tree/evidence/web)

### Configuration composition

Configuration is recursive, right-biased map composition:

```math
\begin{aligned}
(A\oplus B)[k]&=\begin{cases}
A[k] & k\notin\mathrm{keys}(B)\\
A[k]\oplus B[k] & A[k],B[k]\text{ are maps}\\
B[k] & \text{otherwise}
\end{cases}\\
C&=(\mathrm{defaults}\oplus\mathrm{profile})\oplus\mathrm{overrides}
\end{aligned}
```

```julia
configuration(previous, proposed) = proposed
configuration(previous::NamedTuple, proposed::NamedTuple) = merge(previous, (; (name => configuration(get(previous, name, nothing), value) for (name, value) in pairs(proposed))...))
```

Overriding `limits.turns` preserves `limits.tokens`; overriding the model name preserves its configured endpoint and options. Protocol-derived defaults are materialized after composition. An omitted authentication profile follows the selected model protocol; explicitly supplied credentials and endpoints retain precedence.

Compose executable plugin layers separately from TOML settings. For example, an embedded profile can keep the default provider while choosing flat terminal cards and an in-memory journal:

```julia
plugins = merge(baseplugins(), terminalactivityprofile(:flat), (; journal=MemoryJournal()))
agent = configuredagent("examples/profile.toml"; plugins)
```

`terminalactivityprofile(:grouped)` selects the default JF3-style activity. The layer replaces only the terminal callback; the same profile can independently compose provider, tool, or storage callbacks.

| Command | Operation |
|---|---|
| `/new NAME` | Start a separate session |
| `/switch NAME` | Select an existing session |
| `/fork NAME [THROUGH]` | Select an explicit prefix into a new session |
| `/resume NAME` | Queue a restoration after earlier work; return a handle immediately |
| `/model ID` | Set the model for subsequent runs |
| `/skills NAMES` | Select discovered instruction resources |
| `/agents` | Show task completion states |
| `/cancel` | Stop further actions in the selected session's active and queued runs, including their children |
| `/compact [SUMMARY]` | With no argument, summarize earlier context using Fast and keep the newest turn intact. A supplied summary replaces the projected context without making a model request. Both retain the original journal. |
| `/settings` | Show model configuration |
| `/help`, `/quit` | Commands and application exit |

Enter submits. Tab switches sessions on an empty draft. Page Up/Down scroll the transcript. Esc requests cancellation. Key mappings are ordinary data overrides.

The supplied tools are `read`, `write`, `list`, `search`, `shell`, `julia`, `spawn`, `agentresult`, and `agents`. Code workspaces are session-local and live in the current Julia process. Julia's native world-age and parallel top-level-definition rules still apply to evaluated definitions.

### Live terminal styling and graphics

In `jf`, ask the agent to change its palette, add a sidebar, or draw a chart directly in the conversation. The terminal's Julia tool uses the same session workspace as ordinary code and exposes the JF3-style `screen` display target and `Tachikoma` module. For example:

```julia
display(screen, Tachikoma.ALL_THEMES[2])
display(screen, (; rows=5, draw=(buffer, area) -> begin
    canvas = Tachikoma.Canvas(area.width, area.height)
    Tachikoma.line!(canvas, 0, 0, 2 * area.width - 1, 4 * area.height - 1)
    Tachikoma.render(canvas, area, buffer)
end))
```

Use `display(screen, pixels)` for a height-by-width matrix of `Tachikoma.ColorRGBA` (native Kitty or sixel graphics with a braille fallback). For other packages' widgets or plots, supply `draw_frame(frame, area)` and render through Tachikoma's frame APIs. A named panel uses `display(screen, :name => (; layout, draw))`, where `layout(area)` returns the chat and panel rectangles; remove it with `display(screen, :name => nothing)`. An empty chat rectangle allows a full-screen view. Keep render callbacks short and draw only inside the supplied area.

Changes affect only the session in the running terminal. Type `/reset-ui` and press Enter to clear them, even if a full-screen view hides the composer. Styling changes do not edit source or recompile the app. Rendered views are not persisted in the journal.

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

Restoration uses the same threaded run API with an empty action policy. The worker awaits the preceding session run, reads the journal, and publishes the restored session without re-executing actions. The host lock covers scheduling only. Disk journal locks are scoped to individual sessions.

Logging receives diagnostic notices separately from journal storage; callbacks run synchronously in the publishing task. Skills are instruction resources loaded from selected `SKILL.md` files. Usage projects provider-reported counts from history, with thinking included in total output and exposed separately as reasoning. Imported protocol histories are encoded for the destination; native continuation blocks and signatures remain unchanged.

With supplied per-million rates, the cost estimate is:

```math
\widehat C=10^{-6}\left((n_{\mathrm{in}}-n_{\mathrm{cached}})p_{\mathrm{in}}+n_{\mathrm{cached}}p_{\mathrm{cached}}+n_{\mathrm{out}}p_{\mathrm{out}}\right).
```

Provider-specific billing categories, such as cache-write duration, can be represented by replacing the usage plugin.

Core functions assume valid inputs. The HTTP boundary validates browser requests; the execution kernel has no custom retry or rollback layer.

## Manual verification

Run `jf` in an isolated workspace using a live ChatGPT subscription and the latest Luna model at `max` thinking. Exercise the behavior in the app and capture screenshots or video with [Tachikoma recording](https://kahliburke.github.io/Tachikoma.jl/dev/recording). For `jf web`, use an isolated browser and capture the equivalent interaction there. Record the build, the steps taken, and what was actually observed. CI precompiles the package; it does not run the manual checks.

The [evidence branch](https://github.com/D3MZ/julia-forever-5/tree/evidence) preserves older measurements, reports, and screenshots for reference. Those artifacts describe their recorded builds, not the current one.

## Source layout

| File | Responsibility |
|---|---|
| `src/JuliaForever5.jl` | Import Cordis and load the plugins |
| `src/plugins/{load,profile,registry}.jl` | Plugin loading, default profile, and Cordis publication |
| `src/plugins/{protocol,policy,runner,host,observers}.jl` | History, scheduling, sessions, and notice subscriptions |
| `src/plugins/{context,spawn,usage,limits}.jl` | Context, child work, accounting, and limits |
| `src/plugins/{tools,files,shell,code}.jl` | Tool routing and workspace capabilities |
| `src/plugins/{journal,logging,skills,configuration}.jl` | Persistence, diagnostics, resources, and configuration |
| `src/plugins/{provider,responses,authentication}.jl` | Model protocols, SSE transport, and credentials |
| `src/plugins/ChatGPT/`, `src/plugins/Codex/` | Subscription providers, sign-in, and Codex media |
| `src/plugins/{commands,keybindings,presentation,cli}.jl` | Commands, shared views, and line-oriented I/O |
| `src/plugins/Terminal/` | Tachikoma model, activity, display, usage, voice, and workspace |
| `src/plugins/Web/`, `src/plugins/catalogue.jl` | HTTP, rendering, component controls, and browser assets |

References: [MIT Axiomatic Design](https://web.mit.edu/axiom/www/introduction.shtml), [Julia thread pools and task migration](https://docs.julialang.org/en/v1/manual/multi-threading/), [Threads.@spawn](https://docs.julialang.org/en/v1/base/multi-threading/#Base.Threads.@spawn), [Events and ordering](https://docs.julialang.org/en/v1/base/parallel/#Base.Event), [World-age boundaries](https://docs.julialang.org/en/v1/base/base/#Base.invokelatest), [Tachikoma](https://github.com/kahliburke/Tachikoma.jl), [HTTP client/SSE](https://juliaweb.github.io/HTTP.jl/stable/api/client/), [Gemini token accounting](https://aistudio.google.com/api-reference/generate-content), [Gemini imported histories](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/thinking/thought-signatures), [Claude reasoning accounting](https://platform.claude.com/docs/en/build-with-claude/thinking-steering-and-cost).
