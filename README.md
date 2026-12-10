# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FD3MZ%2FJuliaForever.jl%2Frefs%2Fheads%2Fgenerated%2Fsource-tokens%2Fsource-tokens.json)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/48637104927 "Benchmark run")** | [`7631090`](https://github.com/D3MZ/JuliaForever.jl/commit/76310905deb3c3a489acaaa22cab3ac03d002d3b) | 370.32 ms | 799.40 ms | 501.15 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`1a6ac0b`](https://github.com/earendil-works/pi/commit/1a6ac0bd5f435e21e35f1f9314ac24765664820d) | 265.64 ms | 439.05 ms | 135.94 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`9c2670d`](https://github.com/deepseek-ai/deepseek-harness/commit/9c2670d3bce5275e0d1610272958121af87787bb) / [`55b33ae`](https://github.com/ccch1mneyyy/dsh-TUI/commit/55b33aea793f34e3cab48a5579f3e7595031e72e) | 84.51 ms | 4,617.46 ms | 477.49 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`4278391`](https://github.com/anthropics/claude-code/commit/4278391cc7541415b7cb30a2789a93fdc133aa5d) | 11.48 ms | 124.76 ms | 147.23 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`131c562`](https://github.com/openai/codex/commit/131c5624e2f3e6f26b062c41594b1a53d8eb1981) | 7.38 ms | 313.28 ms | 202.73 MiB |
<!-- harness-benchmark:end -->

| Harness | Tokens | API equivalent | Time | Passed |
|---|---|---:|---:|---:|
| JF | `↑115k ↓18k R611k CH84.1%` | $0.02685 | 9m10 | 3/4 |
| Pi | `↑113k ↓20k R1.0M CH90.0%` | $0.03128 | 8m59 | 3/4 |

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
