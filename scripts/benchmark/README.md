# Comparable harness measurements

Use one Linux x86-64 machine and a fresh workspace/configuration per harness. Resolve the npm `latest` tags at run time; record exact versions and package locks. Native Claude and Codex distributions are preferred to Node launch wrappers. DSH is a developer preview; the runner installs the separately versioned `@deepseek-harness-tui/dsh-tui` profile when compatible. A web-server startup is never substituted for a TUI.

## Compiled Julia Forever

From the repository root, with Julia 1.14.0-beta2:

```sh
julia +1.14.0-beta2 --project --threads=4,1 scripts/benchmark/build.jl build/juliaforever
build/juliaforever/bin/juliaforever --version
```

The app compiles the production terminal entry point, not a simulated TUI. The local installer uses the same builder. PackageCompiler compiles a non-incremental native-target app with sysimage compression and a real render workload. The full directory includes Julia's runtime and libraries. Do not remove the compiler, dynamic evaluation, or plugin registration to win a benchmark. Archive compression is separate from sysimage compression. Report the installed payload with `du -sb build/juliaforever`. Record Julia and PackageCompiler versions from the build log.

## Protocol

- Cold start: fresh process executing `--version` in a warmed filesystem; measure elapsed wall time with a monotonic clock and peak direct-child RSS via Linux `wait4` (includes process creation overhead; not a model call). This is not an OS-cache-cold benchmark.
- First TUI paint: time from process launch to first visible ready-screen update in a 120×36 PTY. Exclude ANSI control-only updates, error output, and first-run login/setup screens from usable-session results.
- Idle session RSS: summed process-tree RSS after the input-ready TUI has stabilized for two seconds. RSS may double-count shared pages; do not compare this directly with PSS. No inference calls.
- Record exact argv, installed payload including required runtime, raw trials and median. Raw trials support dispersion analysis; the README reports medians only. Report failures as missing, not zero. Benchmark after dependency installation; never count download time as launch time.
- No API secrets are required for version startup or for a UI that supports offline startup. If an agent requires authorization for a ready session, mark that metric unavailable until configured locally.

## Execution

`python -m pip install psutil pyte==0.8.2`

`python scripts/benchmark/run.py build/juliaforever benchmark-evidence --trials 10`

Node 24, npm, pnpm, curl, GNU du and Linux PTY support are required. Competitor installers and npm dependency resolution run before timed trials. Each agent uses a separate home and working directory. The [benchmark workflow](../../.github/workflows/benchmark.yml) measures with read-only repository access. The publication job replaces only the table between the README markers on the latest `main`. The Julia Forever row links to the run with the measured commit, raw trials, and reasons for missing metrics (`—`).

Verify behavior separately in the running app as described in the main README. A startup benchmark is not evidence that an interactive workflow works.
