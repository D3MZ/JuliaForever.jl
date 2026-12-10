# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FD3MZ%2FJuliaForever.jl%2Frefs%2Fheads%2Fgenerated%2Fsource-tokens%2Fsource-tokens.json)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/48598188002 "Benchmark run")** | [`577a4d9`](https://github.com/D3MZ/JuliaForever.jl/commit/577a4d9c069c56da249ffc60aa41db104dbf33ca) | 300.66 ms | 606.67 ms | 480.12 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`1a6ac0b`](https://github.com/earendil-works/pi/commit/1a6ac0bd5f435e21e35f1f9314ac24765664820d) | 187.23 ms | 350.45 ms | 135.95 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`9c2670d`](https://github.com/deepseek-ai/deepseek-harness/commit/9c2670d3bce5275e0d1610272958121af87787bb) / [`55b33ae`](https://github.com/ccch1mneyyy/dsh-TUI/commit/55b33aea793f34e3cab48a5579f3e7595031e72e) | 68.43 ms | 3,406.44 ms | 468.22 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`4278391`](https://github.com/anthropics/claude-code/commit/4278391cc7541415b7cb30a2789a93fdc133aa5d) | 7.94 ms | 92.02 ms | 146.08 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`e238de1`](https://github.com/openai/codex/commit/e238de1bcd1053af0d24da373a37391f5dd4df63) | 5.20 ms | 300.53 ms | 173.79 MiB |
<!-- harness-benchmark:end -->

| Harness | Tokens | API equivalent | Time | Passed |
|---|---|---:|---:|---:|
| JF | `↑115k ↓18k R611k CH84.1%` | $0.02685 | 9m10 | 3/4 |
| Pi | `↑113k ↓20k R1.0M CH90.0%` | $0.03128 | 8m59 | 3/4 |

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
