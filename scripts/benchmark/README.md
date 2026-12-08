# Comparable harness measurements

Run every harness on the same machine (Ubuntu x86-64 in CI), with separate workspaces and configuration. Resolve the npm `latest` tags at run time; record exact versions and package locks. Native Claude and Codex distributions are preferred to Node launch wrappers. DSH is a developer preview; the runner installs the separately versioned `@deepseek-harness-tui/dsh-tui` profile when compatible. A web-server startup is never substituted for a TUI.

## Compiled Julia Forever

From the repository root, with Julia 1.14.0-beta2:

```sh
julia +1.14.0-beta2 --project --threads=4,1 scripts/benchmark/build.jl build/juliaforever
build/juliaforever/bin/juliaforever --version
```

The app compiles the production terminal entry point, not a simulated TUI. The local installer uses the same builder. PackageCompiler compiles a non-incremental native-target app with sysimage compression and a real render workload. The full directory includes Julia's runtime and libraries. Do not remove the compiler, dynamic evaluation, or plugin registration to win a benchmark. Record Julia and PackageCompiler versions from the build log.

## Protocol

- Cold start: elapsed wall time to run `--version` as a fresh process with a warmed filesystem, including process creation. This is not an OS-cache-cold benchmark.
- First TUI paint: time to the normal composer in a 120×36 PTY. The benchmark verifies that the composer echoes and removes typed text. It never submits a prompt.
- Session RSS: summed process-tree RSS two seconds after the composer is cleared. RSS can double-count shared pages; do not compare this directly with PSS. Codex uses `--no-daemon` so its app server is included in each sample.
- Sessions use disposable homes and workspaces. DSH and Claude Code have first-run preferences preconfigured; Claude Code and Codex point to an offline loopback endpoint. No real credentials or inference calls are used.
- Record exact argv, raw trials and medians after installation, excluding download time. A failed trial remains visible in the run artifacts and prevents publication of an incomplete table.

## Execution

`python -m pip install psutil pyte==0.8.2`

`python scripts/benchmark/run.py build/juliaforever benchmark-evidence --trials 10`

Linux or macOS with Node 24, npm, pnpm and curl is required. The [benchmark workflow](../../.github/workflows/benchmark.yml) runs on relevant pushes to `main`, on a daily schedule, and on demand. It measures with read-only repository access and replaces only the generated README section after all five rows pass. The Julia Forever row links to the run and its raw measurements.

Verify behavior separately in the running app as described in the main README. A startup benchmark is not evidence that an interactive workflow works.
