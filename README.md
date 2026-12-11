# Julia Forever

[![CI](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/ci.yml)
[![Julia source tokens](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/source-tokens/source-tokens.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/source-tokens.yml)

A [Cordis.jl](https://github.com/D3MZ/Cordis.jl)-backed Julia agent harness with event histories, threaded runs, and built-in terminal and web interfaces. Its plugin design draws on [information hiding](https://en.wikipedia.org/wiki/Information_hiding) and [axiomatic design](https://en.wikipedia.org/wiki/Axiomatic_design). Requires Julia 1.14.0-beta2 or later.

One agent per prompt. Agents run concurrently in the same chat and can look up other prompts and finished replies with `messages`.

<!-- harness-benchmark:start -->
| Agent | Commit | Cold start | First TUI paint | Session RSS |
|---|---|---:|---:|---:|
| **[Julia Forever](https://github.com/D3MZ/JuliaForever.jl/actions/runs/48673166265 "Benchmark run")** | [`813c71c`](https://github.com/D3MZ/JuliaForever.jl/commit/813c71c23606409fd26a19a096d031bf639b873b) | 339.69 ms | 846.68 ms | 495.77 MiB |
| [Pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) | [`85d8aa1`](https://github.com/earendil-works/pi/commit/85d8aa1104042064da11f68c1f77cbd931dbb769) | 231.47 ms | 421.22 ms | 136.53 MiB |
| [DSH](https://www.npmjs.com/package/@deepseek-ai/dsh) | [`9c2670d`](https://github.com/deepseek-ai/deepseek-harness/commit/9c2670d3bce5275e0d1610272958121af87787bb) / [`55b33ae`](https://github.com/ccch1mneyyy/dsh-TUI/commit/55b33aea793f34e3cab48a5579f3e7595031e72e) | 83.22 ms | 4,133.56 ms | 475.77 MiB |
| [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) | [`4278391`](https://github.com/anthropics/claude-code/commit/4278391cc7541415b7cb30a2789a93fdc133aa5d) | 8.57 ms | 113.44 ms | 146.97 MiB |
| [Codex](https://www.npmjs.com/package/@openai/codex) | [`131c562`](https://github.com/openai/codex/commit/131c5624e2f3e6f26b062c41594b1a53d8eb1981) | 5.78 ms | 311.97 ms | 208.84 MiB |
<!-- harness-benchmark:end -->

### Task benchmark: Blender radio render

| Harness | Tokens | API equivalent | Time | Passed |
|---|---|---:|---:|---:|
| JF | `↑44.5k ↓19.9k R344.6k CH88.6%` | $0.01784 | 9m28 | 7/7 |
| Pi | `↑120.2k ↓21.6k R720k CH85.7%` | $0.03001 | 9m32 | 7/7 |

[![Tracked Julia lines colored by when they were last edited](https://raw.githubusercontent.com/D3MZ/JuliaForever.jl/refs/heads/generated/julia-history/charts/default.svg)](https://github.com/D3MZ/JuliaForever.jl/actions/workflows/julia-history.yml)
