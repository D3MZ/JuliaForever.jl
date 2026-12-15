# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/source-tokens/source-tokens.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/49626122221 "Benchmark run")** | [`507881e`](https://github.com/D3MZ/JuliaForever.jl/commit/507881e15e4238c1b4b90eb0ad7812793545c554) | 374.13 ms | 630.82 ms | 469.96 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`23b38e6`](https://github.com/earendil-works/pi/commit/23b38e60d3506a7fefc2b31db65e680f4d7a8350) | 246.38 ms | 412.97 ms | 136.92 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`3c8592f`](https://github.com/deepseek-ai/deepseek-harness/commit/3c8592f5417a5cb74e52832ac656260f3a3b58ee) / [`6c1aaa8`](https://github.com/ccch1mneyyy/dsh-TUI/commit/6c1aaa8a280df5fa3b11d00245ea40f2767076a5) | 94.09 ms | 2,700.61 ms | 344.07 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`cc44566`](https://github.com/anthropics/claude-code/commit/cc4456619c7e1019f5005a626481190c1b72a85d) | 8.45 ms | 110.51 ms | 142.15 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`50c90d2`](https://github.com/openai/codex/commit/50c90d2e9294930c2a5ee77eb106498f1e2a096e) | 5.60 ms | 309.22 ms | 175.41 MiB |
<!-- harness-benchmark:end -->

### Task benchmark: GPT-6 Luna Max

| Task | Harness | Tokens | API equivalent | Time | Passed |
|---|---|---|---:|---:|---:|
| **Suite total** | [JF `c22b39c`](https://github.com/D3MZ/JuliaForever.jl/commit/c22b39cdb1be425cc2a15da44f3c97c4aa73597a) | `↑490.5k ↓175.6k R5.3M CH91.5%` | $0.18989 | 74m15 | 26/29 (2/4 tasks) |
| **Suite total** | [Pi 1.10.0](https://www.npmjs.com/package/@earendil-works/pi-coding-agent/v/1.10.0) | `↑377.6k ↓204.8k R8.76M CH95.9%` | $0.22781 | 78m19 | 25/29 (2/4 tasks) |
| Futures tape | JF | `↑65.5k ↓27.2k R310.9k CH82.6%` | $0.02326 | 9m21 | 7/7 |
| Futures tape | Pi | `↑98.8k ↓32k R1.53M CH93.9%` | $0.04118 | 12m45 | 7/7 |
| Catchment math | JF | `↑77k ↓24.5k R275.3k CH78.1%` | $0.02270 | 10m49 | 7/7 |
| Catchment math | Pi | `↑39.1k ↓28.7k R332.4k CH89.5%` | $0.02156 | 9m15 | 7/7 |
| Rigged jacket | JF | `↑136.1k ↓43.6k R1.06M CH88.6%` | $0.04605 | 18m28 | 6/7 |
| Rigged jacket | Pi | `↑102.5k ↓48.2k R2.13M CH95.4%` | $0.05558 | 20m36 | 5/7 |
| [64 KiB sea arch](https://www.demetriusmichael.com/posts/64k-demoscene-benchmark/prompts/261208-nature-scene.txt) | JF | `↑212k ↓80.3k R3.65M CH94.5%` | $0.09789 | 35m36 | 6/8 |
| [64 KiB sea arch](https://www.demetriusmichael.com/posts/64k-demoscene-benchmark/prompts/261208-nature-scene.txt) | Pi | `↑137.1k ↓96k R4.78M CH97.2%` | $0.10948 | 35m43 | 6/8 |

#### Blender inspection-arm holdout (`rig-j`)

| Harness | Tokens | API equivalent | Time (7m30 cap) | Passed | Calls |
|---|---|---:|---:|---:|---:|
| [JF `c22b39c`](https://github.com/D3MZ/JuliaForever.jl/commit/c22b39cdb1be425cc2a15da44f3c97c4aa73597a) | `↑32.6k ↓17.9k R253.3k CH88.6%` | $0.01476 | 6m55 | 5/5 | 18 |
| [Pi 1.10.0](https://www.npmjs.com/package/@earendil-works/pi-coding-agent/v/1.10.0) | `↑18.2k ↓9.4k R138.4k CH88.4%` | $0.00792 | 3m58 | 5/5 | 15 |

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
