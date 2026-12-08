# README evidence

Source: [`b8337d892746`](https://github.com/D3MZ/JuliaForever.jl/commit/b8337d8927462de5c6619455a22c963ecb9d7fb7) · Captured 2026-12-08 UTC on macOS arm64 with Julia 1.14.0-beta2.

## Component replacement

Measured the 20-role base profile. For each column, a fresh marker replaced one registered callback via `updateplugins!`. Each row compares that slot with the original using `!==`. Restored the original before moving to the next column. All 20 replacements changed exactly their own slot, with zero off-diagonal changes.

[Matrix](axiomatic.svg) · [Raw Julia output](replacement.toml). This measures callback identity, not the functional influence of arbitrary implementations.

## Behavioral contracts

Used the compiled `jf` and `jf web` in isolated workspaces with the ChatGPT subscription on `gpt-6-luna` at `max` and Fast disabled. The live-registration capture used the same source in an embedded host. Chromium viewports were 1320×860 and 430×932; terminal frames came from a private 114×20 PTY. Browser navigation, terminal input and capture did not use the active desktop session.

| Status | Contract | Observation | Participating roles | Evidence |
|---|---|---|---|---|
| Passed probe | Streamed reply and Julia tool recovery | In `jf web`, the model read a local fixture containing three readings, called Julia, recovered from an unqualified `mean` call, and streamed the final mean of 21 °C. | provider, tools, files, code, web | [Desktop](desktop-chat.png) · [Mobile](mobile-chat.png) |
| Passed probe | Terminal child result is retrieved explicitly | The parent invoked `spawn` for `square`, `square` finished with `144`, and the parent retrieved it with `agentresult` before replying `Child returned 144.` The trace had separate parent and child run events. | provider, spawn, tools, kernel, terminal | [Terminal](swarm.png) · [Trace](terminal-trace.tsv) |
| Passed probe | Disk resume does not rerun actions | Restarted `jf` in the same isolated workspace and ran `/resume main`. The reply reappeared; the diagnostic timeline still contained four provider requests and no new tool calls. | journal, kernel, terminal | [Restored terminal](resume.png) · [Trace](terminal-trace.tsv) |
| Passed probe | Component toggle survives browser reload | Disabled Shell from Components. The host stopped advertising `shell`; the browser still displayed it as disabled after reload. Re-enabling made `shell` available again. | Cordis, kernel, tools, web | [Catalogue](components.png) · [Disabled filter](components-filtered.png) |
| Passed probe | A running web host discovers a new role | Registered an optional Temperature converter callback on an already running embedded host. The catalogue grew from 22 to 23 rows; reopening Components displayed the role without restarting the host or rebuilding the frontend. No model tool was added. | Cordis, kernel, web | [Live registration](components-discovered.png) |
| Documented limit | Terminal completion uses built-in names | The terminal completes the built-in vocabulary, not names accepted only by a replacement command callback. | commands, terminal | [Source](https://github.com/D3MZ/JuliaForever.jl/blob/b8337d8927462de5c6619455a22c963ecb9d7fb7/src/plugins/Terminal/input.jl) |
| Documented limit | Notice logging is synchronous | `publish` calls the logging callback before emitting the notice. A slow or failing logger is not isolated from the publishing task. | logging, kernel | [Source](https://github.com/D3MZ/JuliaForever.jl/blob/b8337d8927462de5c6619455a22c963ecb9d7fb7/src/plugins/runner.jl) |
| Documented limit | Captured callbacks are not resource leases | Publishing and withdrawing a callback changes the registry snapshot. The registry does not own its captured resources or wait for users before external teardown. | Cordis, kernel | [Source](https://github.com/D3MZ/JuliaForever.jl/blob/b8337d8927462de5c6619455a22c963ecb9d7fb7/src/plugins/registry.jl) |
| Documented limit | Sharing one channel is not broadcast | A separate host subscription is needed per simultaneous observer. Supplying the same Channel to multiple readers lets them compete for notices. | kernel, terminal, web, cli | [Source](https://github.com/D3MZ/JuliaForever.jl/blob/b8337d8927462de5c6619455a22c963ecb9d7fb7/src/plugins/observers.jl) |
| Not verified | Concurrent and queued profile replacement | The replacement measurement is sequential. The older coordinated concurrent and queued-run probes were not rerun. | Cordis, provider, kernel | [Source](https://github.com/D3MZ/JuliaForever.jl/blob/b8337d8927462de5c6619455a22c963ecb9d7fb7/src/plugins/host.jl) |
| Not verified | Functional independence and shared state | Neither the measured callback-identity matrix nor these scenarios prove arbitrary behavioral substitution, full functional independence, or isolation from shared mutable state. | Cordis, kernel | [Source](https://github.com/D3MZ/JuliaForever.jl/blob/b8337d8927462de5c6619455a22c963ecb9d7fb7/src/plugins/registry.jl) |

This is a scoped manual snapshot, not a CI gate. The [earlier, broader audit](https://github.com/D3MZ/JuliaForever.jl/blob/b90cb5c8f86f274e7840f32734c4ea5f6685148f/contracts.md) describes its own build and probes.
