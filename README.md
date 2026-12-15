# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/source-tokens/source-tokens.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/49622371130 "Benchmark run")** | [`3a15525`](https://github.com/D3MZ/JuliaForever.jl/commit/3a15525a98b2e613f5e92bfc46cd2db39207f851) | 382.82 ms | 630.55 ms | 472.54 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`23b38e6`](https://github.com/earendil-works/pi/commit/23b38e60d3506a7fefc2b31db65e680f4d7a8350) | 221.64 ms | 403.70 ms | 133.96 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`3c8592f`](https://github.com/deepseek-ai/deepseek-harness/commit/3c8592f5417a5cb74e52832ac656260f3a3b58ee) / [`6c1aaa8`](https://github.com/ccch1mneyyy/dsh-TUI/commit/6c1aaa8a280df5fa3b11d00245ea40f2767076a5) | 88.58 ms | 2,638.96 ms | 351.25 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`cc44566`](https://github.com/anthropics/claude-code/commit/cc4456619c7e1019f5005a626481190c1b72a85d) | 6.97 ms | 105.06 ms | 141.91 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`50c90d2`](https://github.com/openai/codex/commit/50c90d2e9294930c2a5ee77eb106498f1e2a096e) | 5.55 ms | 308.34 ms | 174.51 MiB |
<!-- harness-benchmark:end -->

### Task benchmark: GPT-6 Luna Max

| Task | Harness | Tokens | API equivalent | Time | Passed |
|---|---|---|---:|---:|---:|
| **Suite total** | [JF](https://github.com/D3MZ/JuliaForever.jl/commit/1eb5c531bb5bb3151e5ee179c5f8247168baf7c4) | `↑540.1k ↓227.4k R16.14M CH96.8%` | ≥$0.32914 | 100m01 | 18/29 (1/4 tasks) |
| **Suite total** | [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent/v/1.9.0) | `↑426.2k ↓218.7k R10.57M CH96.1%` | $0.25766 | 81m47 | 23/29 (1/4 tasks) |
| Futures tape | JF | `↑126.3k ↓25.6k R1.26M CH90.9%` | $0.03801 | 9m06 | 3/7 |
| Futures tape | Pi | `↑83.9k ↓20.7k R648.7k CH88.5%` | $0.02523 | 6m56 | 4/7 |
| Catchment math | JF | `↑44.3k ↓24.6k R455.8k CH91.2%` | $0.02129 | 8m55 | 7/7 |
| Catchment math | Pi | `↑48.2k ↓32.5k R359.3k CH88.2%` | $0.02467 | 10m39 | 7/7 |
| Rigged jacket | JF | `↑152.2k ↓50.9k R1.44M CH90.4%` | ≥$0.05509 | 22m00 (cap) | 3/7 |
| Rigged jacket | Pi | `↑97.5k ↓50.2k R1.52M CH94.0%` | $0.05004 | 21m31 | 6/7 |
| [64 KiB sea arch](https://www.demetriusmichael.com/posts/64k-demoscene-benchmark/prompts/261208-nature-scene.txt) | JF | `↑217.4k ↓126.3k R12.99M CH98.4%` | ≥$0.21475 | 60m00 (cap) | 5/8 |
| [64 KiB sea arch](https://www.demetriusmichael.com/posts/64k-demoscene-benchmark/prompts/261208-nature-scene.txt) | Pi | `↑196.6k ↓115.3k R8.04M CH97.6%` | $0.15772 | 42m41 | 6/8 |

#### Blender inspection-arm holdout (`rig-j`)

| Harness | Tokens | API equivalent | Time | Passed | Calls |
|---|---|---:|---:|---:|---:|
| JF `d244ea8` | `↑21.5k ↓12.8k R99.6k CH82.2%` | $0.00955 | 5m01 | 5/5 | 13 |
| [Pi 1.9.0](https://www.npmjs.com/package/@earendil-works/pi-coding-agent/v/1.9.0) | `↑29.5k ↓11.8k R256.6k CH89.7%` | $0.01142 | 5m02 | 5/5 | 22 |

Both harnesses repaired the same rig in fresh workspaces with the same prompt and 7m30 cap. Both passed all five checks, including reopening the scene, checking the motion and gasket, and rendering both views. JF cost 16.3% less at API-equivalent rates; wall time differed by 0.6s. This pair is separate from the suite above. The earlier attempt was excluded after Pi's provider stream ended early.

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
