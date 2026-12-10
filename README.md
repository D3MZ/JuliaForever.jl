# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FD3MZ%2FJuliaForever.jl%2Frefs%2Fheads%2Fgenerated%2Fsource-tokens%2Fsource-tokens.json)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/48639117494 "Benchmark run")** | [`c024a29`](https://github.com/D3MZ/JuliaForever.jl/commit/c024a29ff5d7e57000f2903590cf9979704e1f7d) | 357.79 ms | 736.85 ms | 487.88 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`1a6ac0b`](https://github.com/earendil-works/pi/commit/1a6ac0bd5f435e21e35f1f9314ac24765664820d) | 235.16 ms | 422.00 ms | 133.52 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`9c2670d`](https://github.com/deepseek-ai/deepseek-harness/commit/9c2670d3bce5275e0d1610272958121af87787bb) / [`55b33ae`](https://github.com/ccch1mneyyy/dsh-TUI/commit/55b33aea793f34e3cab48a5579f3e7595031e72e) | 80.88 ms | 4,330.55 ms | 477.80 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`4278391`](https://github.com/anthropics/claude-code/commit/4278391cc7541415b7cb30a2789a93fdc133aa5d) | 8.67 ms | 104.60 ms | 146.29 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`131c562`](https://github.com/openai/codex/commit/131c5624e2f3e6f26b062c41594b1a53d8eb1981) | 6.46 ms | 310.14 ms | 176.37 MiB |

*10-trial medians on Ubuntu x86-64. Third-party commits come from public release tags (DSH: CLI / TUI). [Benchmark method](scripts/benchmark/README.md).*
<!-- harness-benchmark:end -->

| Harness | Tokens | API equivalent | Time | Passed |
|---|---|---:|---:|---:|
| JF | `↑115k ↓18k R611k CH84.1%` | $0.02685 | 9m10 | 3/4 |
| Pi | `↑113k ↓20k R1.0M CH90.0%` | $0.03128 | 8m59 | 3/4 |

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
