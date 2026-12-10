# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FD3MZ%2FJuliaForever.jl%2Frefs%2Fheads%2Fgenerated%2Fsource-tokens%2Fsource-tokens.json)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/48635319532 "Benchmark run")** | [`74ef2b9`](https://github.com/D3MZ/JuliaForever.jl/commit/74ef2b9dcc57771613e55701100602916603a680) | 297.60 ms | 615.80 ms | 477.45 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`1a6ac0b`](https://github.com/earendil-works/pi/commit/1a6ac0bd5f435e21e35f1f9314ac24765664820d) | 189.78 ms | 354.47 ms | 133.93 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`9c2670d`](https://github.com/deepseek-ai/deepseek-harness/commit/9c2670d3bce5275e0d1610272958121af87787bb) / [`55b33ae`](https://github.com/ccch1mneyyy/dsh-TUI/commit/55b33aea793f34e3cab48a5579f3e7595031e72e) | 69.77 ms | 3,481.47 ms | 468.24 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`4278391`](https://github.com/anthropics/claude-code/commit/4278391cc7541415b7cb30a2789a93fdc133aa5d) | 7.65 ms | 91.55 ms | 146.29 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`131c562`](https://github.com/openai/codex/commit/131c5624e2f3e6f26b062c41594b1a53d8eb1981) | 5.64 ms | 302.80 ms | 207.65 MiB |

*10-trial medians on Ubuntu x86-64. Third-party commits come from public release tags (DSH: CLI / TUI). [Benchmark method](scripts/benchmark/README.md).*
<!-- harness-benchmark:end -->

| Harness | Tokens | API equivalent | Time | Passed |
|---|---|---:|---:|---:|
| JF | `↑115k ↓18k R611k CH84.1%` | $0.02685 | 9m10 | 3/4 |
| Pi | `↑113k ↓20k R1.0M CH90.0%` | $0.03128 | 8m59 | 3/4 |

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)

## Plugin profiles

Use `merge` to replace a callback in an `AgentSpec`:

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

Replacing a callback leaves other callback objects unchanged: disabling Shell removes `shell` from the provider's tool list without replacing the provider.

Retiring a role does not stop a running interface. Run startup and host command dispatch use Julia's `invokelatest` to see new method definitions.

## History and context

A `Session` holds an immutable event tuple. `appendhistory` and `restore(commit)` concatenate tuples, and `fork` selects history for a new session. None mutates the original session or copies its event payloads, which can be mutable.

The default policy reads the last non-receipt event. User messages and tool completions request inference; tool requests schedule execution; a final response schedules no further action.

[`contexthistory`](src/plugins/context.jl) builds a provider-facing tuple without changing the journal. It skips chat message references, applies compaction, places tool completions before trailing receipts, and can replace oversized tool results with references.

The runtime executes actions, writes commits, and publishes notices. Provider deltas are transient notices; complete responses and tool results are committed events.

## Native swarm execution

```julia
parent = Session(:parent)
child = fork(parent, :child; select=identity)

handles = swarm(agent, (
    first=(session=parent, input=UserMessage("Inspect the implementation."), id=:inspect),
    second=(session=child, input=UserMessage("Review the mathematical contracts."), id=:review),
))
```

`spawnrun` and `swarm` return handles without waiting for the result. Each handle owns a task, a notice channel, and a cancellation signal. Runs and tool calls use `Threads.@spawn`. Tools in a batch can overlap; results retain request order.

The host registers root and child handles on `:started` before a one-shot channel releases execution. Unlike ordinary chat prompts, an explicit continuation (`spawnrun(agent, handle, input)`) waits for its predecessor and uses its history. `fetch(handle)` waits in the calling task, not across the host.

The `spawn` tool starts a child with empty history unless `through` selects an inherited prefix. The child's `RunResult` goes to the parent's inbox as an `ActionResult` when the child finishes. The parent can also fetch it (`run`, `session`, `status`, `response`, `error`) with `agentresult`. Continuing from a handle keeps its inbox and child registry.

```julia
handle = spawnrun(agent, session, UserMessage("Work on this."))
stop!(handle)
```

Shared mutable state belongs to owner tasks that receive channel requests: host, plugin registry, journal, cost book, Julia workspaces, CLI output, and web projections. Host session maps use persistent dictionaries, so earlier snapshots remain stable. Same-owner calls execute directly; queued calls preserve the caller's scoped values and return results or errors through reply channels. Closing an owner drains accepted requests. Cancellation, startup, voice stops, and web notifications use channel state instead of application locks, atomics, or conditions. Julia and dependencies still synchronize their own internals.

Cancellation is cooperative at action boundaries. Child controls include the parent's signal. UI event channels do not impose finite-buffer backpressure on inference. The terminal stays in the interactive thread pool; start Julia with `--threads=auto,1`.

## Run the harness

Install the compiled app from a committed checkout with Julia 1.14.0-beta2 and a C compiler:

```sh
scripts/install-jf    # compiles HEAD, then installs ~/.local/bin/jf
jf --settings
jf
```

Install the optional local Git hooks with `git config --local core.hooksPath scripts/git-hooks`. Commits and merges on `main` then run the same install command. It builds the committed tree, not uncommitted edits, and only switches `jf` after compilation and launcher checks succeed. A failure leaves the commit and the last installed app intact; the hook prints the build log path. The installer does not overwrite an unrelated launcher. Set `git config --local jf.binDir /path/on/PATH` to choose a different bin directory. Builds and logs are kept under `${XDG_DATA_HOME:-$HOME/.local/share}/jf`; keep or delete unused releases as needed. Concurrent installs compile into separate immutable release directories and publish the launcher by atomic symlink replacement.

Run **`jf web [PORT]`** for a standalone browser UI at **[http://127.0.0.1:8080](http://127.0.0.1:8080)** by default. It shares `jf`'s sign-in and settings and saves sessions under `.juliaforever/web/`. Use `/web` in the terminal UI for a browser link to that running host instead.

The listener binds loopback. When `cloudflared` is available, the app also offers a one-time HTTPS sign-in link through a Cloudflare Tunnel. Set `enabled = false` under `[cloudflare]` in preferences to keep access local.

The app defaults to **(openai sub) gpt-6.2-sol • max** for Regular work and **gpt-6-luna • low** for Fast tool labels. Run **`jf login`** and open the printed URL to sign in with your ChatGPT subscription. Sign in once even if you already use Pi: `jf` gets its own grant, stores it in `${XDG_STATE_HOME:-$HOME/.local/state}/jf/chatgpt.toml`, and refreshes it without reading or modifying Pi's credentials. The browser must be able to reach `127.0.0.1:1455` on the machine running `jf`. Use `jf logout` to remove just the local `jf` grant.

Credential changes share one authenticated loopback owner across `jf` processes. Its mailbox serializes refresh, login, device creation, and logout; valid credentials still read directly from the atomically replaced file. **Restart all running `jf` processes together when upgrading to this version:** older builds use a separate file-lock protocol and cannot coordinate with this owner.

The Pi SDK bridge is retired. Login and inference both run in Julia; no Pi install, Node.js, or `JF_PI_SDK` is needed. The existing `jf login` grant still works, and subscription inference never falls back to an API key.

Use `/model ID` and `/thinking LEVEL` for the Regular model, `/fastmodel ID` and `/fastthinking LEVEL` for the Fast model, and `/settings` to see both. The two slots are saved independently per protocol; skill selection is shared. Preferences live in `${XDG_CONFIG_HOME:-$HOME/.config}/jf/preferences.toml` (override with `JF_CONFIG`), separate from builds, sessions, and credentials. `JULIAFOREVER_FAST_MODEL` and `JULIAFOREVER_FAST_THINKING` override the Fast slot for a launch without changing preferences.

The terminal follows JF3’s compact Tachikoma layout: one header, a prompt divider, and one collapsed activity card per turn with tool calls. The card shows the latest available tool label, call count, and elapsed time from the first tool request until the run ends. **Ctrl+O** expands or collapses all activity. Click the group to see individual calls, then click a call for input and output. Restored turns still group their calls but have no recorded timer.

The prompt divider shows run status, including concurrent prompts (`2 running`) or queued continuations.

The footer shows session token totals and a Pi-style dollar estimate when prices are known. For subscription models this is the API-equivalent cost of the recorded replies, not a subscription charge.

Click to expand a card or open an HTTP(S) Markdown link; drag across the transcript to select text without activating anything. **Ctrl+X** copies the selection, or the last assistant reply if nothing is selected. **F2** switches to terminal-native mouse handling if you prefer it. **PgUp / PgDn** scroll the transcript in either mode.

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
| Ctrl+G / Ctrl+T | Dictation / live voice |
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

`jf` detects the Codex CLI on `PATH` and enables images, dictation, and live voice. All three use `codex login` with your ChatGPT subscription. Media works alongside any inference provider. Override detection with `JULIAFOREVER_CODEX=0` or `1`, or set `[codex] enabled = false` or `true` in your profile.

- **Images:** ask the agent to generate an image. The Codex tool saves a PNG in the session's `images/` directory, returns its path, and previews it inline in the terminal when FFmpeg is available.
- **Dictation.** Press **Ctrl+G** in the terminal or use the microphone button in the web composer. **Enter** transcribes into the terminal draft and **Esc** discards the recording. Dictation uses FFmpeg on the Julia host.
- **Live voice.** Press **Ctrl+T** or enter `/voice` in the terminal, or use the live voice button in the web composer. **Esc** ends the terminal call. The terminal uses the audio helper included in current Codex CLI packages. The browser uses WebRTC. Live voice is a separate audio conversation.

When Codex media is disabled or unavailable, `OPENAI_API_KEY` with Realtime access enables API-key live voice. That terminal route uses FFmpeg and FFplay.

For embedding, `openaiprofile(; subscription=true)`, `openrouterprofile()`, and `codexprofile()` are configuration layers. For example, `overrides=merge(openrouterprofile(), codexprofile(; inference=false))` selects OpenRouter and enables Codex media.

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

The host owns `ComponentController` and the registry. Web receives snapshot, catalogue, and control callbacks, plus host-provided services such as dictation and live voice. New roles appear without a frontend rebuild. [Web API and component controls](docs/web.md).

![Live web conversation with a file read, a Julia tool result, and the completed reply](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/0ffe4b85bd8c8dd7153d54f3158e58055d38bec5/readme/desktop-chat.png)

[Component catalogue](https://github.com/D3MZ/JuliaForever.jl/blob/0ffe4b85bd8c8dd7153d54f3158e58055d38bec5/readme/components.png) · [Disabled component](https://github.com/D3MZ/JuliaForever.jl/blob/0ffe4b85bd8c8dd7153d54f3158e58055d38bec5/readme/components-filtered.png) · [Live registration](https://github.com/D3MZ/JuliaForever.jl/blob/0ffe4b85bd8c8dd7153d54f3158e58055d38bec5/readme/components-discovered.png) · [Mobile conversation](https://github.com/D3MZ/JuliaForever.jl/blob/0ffe4b85bd8c8dd7153d54f3158e58055d38bec5/readme/mobile-chat.png)

### Plugin discovery

List plugin directories in a profile or in `jf` preferences. Relative paths resolve from the TOML file's directory.

```toml
[plugins]
roots = ["extensions"]
disabled = ["shell"]
```

Each Julia file in a configured directory executes at startup and returns one `Plugin`. For example, `extensions/inspector.jl` can return:

```julia
using JuliaForever5
Plugin(:inspector, _ -> Returns("Inspection available"); name="Inspection")
```

The entry declares the role, callback factory, optional display metadata, and any tool definitions. Julia Forever registers selected roles with Cordis. Existing callback overrides still apply. New in-tree plugins can declare their role with `builtin!` in a `.plugin.jl` file under `src/plugins`.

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
| `/compact [SUMMARY]` | Replace projected context with a local journal summary or the supplied text. No model call; the original journal entries are retained. |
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

`Journal(directory)` appends serialized `Commit` checkpoints to one file per session. `MemoryJournal()` uses the same callable contract. Each commit stores the prior session and its new events; `restore(commit)` appends those events. Native provider blocks remain in the history, including opaque reasoning and continuation data.

Restoration waits for a preceding session run, if any, then loads and publishes the journal state without re-running model or tool calls. The host owner serializes scheduling, prompt journal writes, preference saves, and notice publication through a mailbox. Each journal owner serializes its reads, appends, and cost ledger updates.

Logging receives diagnostic notices separately from journal storage. The publisher waits for its callback; `RunLog` writes records through its own mailbox. Skills are instruction resources loaded from selected `SKILL.md` files. Usage projects provider-reported counts from history, with thinking included in total output and exposed separately as reasoning. Imported protocol histories are encoded for the destination; native continuation blocks and signatures remain unchanged.

With supplied per-million rates, the cost estimate is:

```math
\widehat C=10^{-6}\left((n_{\mathrm{in}}-n_{\mathrm{cached}})p_{\mathrm{in}}+n_{\mathrm{cached}}p_{\mathrm{cached}}+n_{\mathrm{out}}p_{\mathrm{out}}\right).
```

Provider-specific billing categories, such as cache-write duration, can be represented by replacing the usage plugin.

Core functions assume valid inputs. The HTTP boundary validates browser requests; the execution kernel has no custom retry or rollback layer.

## Manual verification

Run `jf` in an isolated workspace using a live ChatGPT subscription and the latest Luna model at `max` thinking. Exercise the behavior in the app and capture screenshots or video with [Tachikoma recording](https://kahliburke.github.io/Tachikoma.jl/dev/recording). For `jf web`, use an isolated browser and capture the equivalent interaction there. Record the build, the steps taken, and what was actually observed. CI precompiles the package and runs `julia --project --threads=4,1 test/runtests.jl`, including concurrent state ownership and independent-process credential tests. It does not run the live-provider manual checks.

[Archived evidence](https://github.com/D3MZ/JuliaForever.jl/tree/b90cb5c8f86f274e7840f32734c4ea5f6685148f) preserves older measurements, reports, and screenshots. Those artifacts describe their recorded builds.

## Source layout

| File | Responsibility |
|---|---|
| `src/JuliaForever5.jl` | Import dependencies and load the plugins |
| `src/plugins/{load,plugin,profile,registry}.jl` | Plugin discovery, default profile, and Cordis publication |
| `src/plugins/{mailbox,protocol,policy,runner,host,observers}.jl` | State ownership, history, scheduling, sessions, and notice subscriptions |
| `src/plugins/{context,spawn,usage,limits}.jl` | Context, child work, accounting, and limits |
| `src/plugins/{tools,files,shell,code}.jl` | Tool routing and workspace capabilities |
| `src/plugins/{journal,logging,skills,configuration}.jl` | Persistence, diagnostics, resources, and configuration |
| `src/plugins/{provider,responses,authentication}.jl` | Model protocols, SSE transport, and credentials |
| `src/plugins/ChatGPT/`, `src/plugins/Codex/` | Subscription providers, sign-in, and Codex media |
| `src/plugins/{commands,keybindings,presentation}.jl`, `src/plugins/cli.plugin.jl` | Commands, shared views, and line-oriented I/O |
| `src/plugins/Terminal/` | Tachikoma model, activity, display, usage, voice, and workspace |
| `src/plugins/Web/` | HTTP, rendering, component controls, and browser assets |

References: [MIT Axiomatic Design](https://web.mit.edu/axiom/www/introduction.shtml), [Julia thread pools and task migration](https://docs.julialang.org/en/v1/manual/multi-threading/), [Threads.@spawn](https://docs.julialang.org/en/v1/base/multi-threading/#Base.Threads.@spawn), [Channels and tasks](https://docs.julialang.org/en/v1/manual/asynchronous-programming/), [World-age boundaries](https://docs.julialang.org/en/v1/base/base/#Base.invokelatest), [Tachikoma](https://github.com/kahliburke/Tachikoma.jl), [HTTP client/SSE](https://juliaweb.github.io/HTTP.jl/stable/api/client/), [Gemini token accounting](https://aistudio.google.com/api-reference/generate-content), [Gemini imported histories](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/thinking/thought-signatures), [Claude reasoning accounting](https://platform.claude.com/docs/en/build-with-claude/thinking-steering-and-cost).
