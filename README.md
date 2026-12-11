# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/source-tokens/source-tokens.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/48703709453 "Benchmark run")** | [`ca23c46`](https://github.com/D3MZ/JuliaForever.jl/commit/ca23c46c0039343a243772845422aed7f43f66f4) | 339.15 ms | 814.03 ms | 528.44 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`85d8aa1`](https://github.com/earendil-works/pi/commit/85d8aa1104042064da11f68c1f77cbd931dbb769) | 226.81 ms | 412.44 ms | 133.73 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`9c2670d`](https://github.com/deepseek-ai/deepseek-harness/commit/9c2670d3bce5275e0d1610272958121af87787bb) / [`55b33ae`](https://github.com/ccch1mneyyy/dsh-TUI/commit/55b33aea793f34e3cab48a5579f3e7595031e72e) | 78.35 ms | 3,777.15 ms | 472.76 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`4278391`](https://github.com/anthropics/claude-code/commit/4278391cc7541415b7cb30a2789a93fdc133aa5d) | 7.99 ms | 103.97 ms | 147.25 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`bc9a4ef`](https://github.com/openai/codex/commit/bc9a4ef2a0554de1e1f8f31733098cf4879efcab) | 5.90 ms | 309.35 ms | 176.30 MiB |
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

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
