# Comparable harness measurements

Use one Linux x86-64 machine and a fresh workspace/configuration per harness. Resolve the npm `latest` tags at run time; record exact versions and package locks. Native Claude and Codex distributions are preferred to Node launch wrappers. DSH is a developer preview and its TUI is a separately versioned optional plugin; do not substitute a web-server startup for a TUI.

## Compiled Julia Forever

From the repository root, with Julia 1.13:

```sh
julia --project --threads=4,1 scripts/benchmark/build.jl build/juliaforever
build/juliaforever/bin/juliaforever --version
```

The staging adapter uses the current production launcher, not a simulated TUI. PackageCompiler compiles a non-incremental native-target app with sysimage compression and a real render workload. The full directory includes Julia's runtime and libraries. Do not remove the compiler, dynamic evaluation, or plugin registration to win a benchmark. Archive compression is separate from sysimage compression. Report the installed payload with `du -sb build/juliaforever`. Record Julia and PackageCompiler versions from the build log.

## Protocol

- Cold start: fresh process executing `--version` in a warmed filesystem; measure elapsed wall time and peak RSS via GNU time. This is not an OS-cache-cold benchmark.
- First TUI paint: time from process launch to first visible screen update in a 120×36 PTY. Exclude ANSI control-only updates, error output, and first-run login/setup screens from usable-session results.
- Idle session RSS: summed process-tree RSS after the input-ready TUI has stabilized for two seconds. RSS may double-count shared pages; do not compare this directly with PSS. No inference calls.
- Record exact argv, installed payload including required runtime, raw trials, median, and dispersion. Report failures as missing, not zero. Benchmark after dependency installation; never count download time as launch time.
- No API secrets are required for version startup or for a UI that supports offline startup. If an agent requires authorization for a ready session, mark that metric unavailable until configured locally.

Run the regular tests and evidence example from the main README as well. A benchmark is not a replacement for functional, axiomatic, or dynamic component tests.
