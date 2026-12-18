# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Usability](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/benchmark.yml/badge.svg?branch=main)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/benchmark.yml)
[![Julia source tokens](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/source-tokens/source-tokens.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

[Usability budget](scripts/benchmark/usability.toml): first visible key ≤300 ms with the intro enabled, p95 input echo ≤1 frame, and ≤10% regression in first key or restored notebook readiness. CI reports startup RSS with and without 128 MiB of inactive history.

Memory target: $M = M_{\mathrm{startup}} + O(V + A + W)$ for visible conversation content, active agents and the retained Julia workspace. CI checks how inactive history affects startup RSS.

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

[![Julia lines by last edit, tokens, and decisions per commit: branches including ternaries, short-circuit AND and OR, excluding multiple dispatch](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
