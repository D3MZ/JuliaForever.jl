"""Measure the packaged jf through a real PTY. No model requests or credentials."""
import argparse
import fcntl
import json
import math
import os
from pathlib import Path
import pty
import select
import shutil
from statistics import median
import struct
import subprocess
import tempfile
import termios
from time import monotonic_ns
import tomllib

import psutil
import pyte


HERE = Path(__file__).resolve().parent
POLICY = tomllib.loads((HERE / "usability.toml").read_text())
DEFAULTS = tomllib.loads((HERE.parents[1] / "src/defaults.toml").read_text())
PERF = DEFAULTS["performance"]
ROWS, COLS = PERF["replay_rows"], PERF["replay_columns"]


def frames(fd, screen):
    stream = pyte.ByteStream(screen)
    while True:
        ready, _, _ = select.select([fd], [], [], PERF["request_seconds"])
        data = os.read(ready[0], 65536)
        received = monotonic_ns()
        stream.feed(data)
        yield received


def measure(pid, fd, screen, fixture):
    updates = frames(fd, screen)
    process = psutil.Process(pid)
    # Never credit the kernel's local echo. Type during the intro, not at its prompt.
    next(t for t in updates if not termios.tcgetattr(fd)[3] & termios.ECHO)
    probe = POLICY["probe"]
    os.write(fd, probe[0].encode())
    first = next(t for t in updates if any(probe[0] in row for row in screen.display))
    marker = "" if fixture == "empty" else f"Restored {POLICY['active_turns']}"

    def restored(lines):
        body = "\n".join(lines[1:-1])
        return "[main]" in lines[0] and marker in body and probe[0] in body

    chat = first if restored(screen.display) else next(t for t in updates if restored(screen.display))
    rss = process.memory_info().rss
    echo = []
    for index, key in enumerate(probe[1:], 2):
        sent = monotonic_ns()
        os.write(fd, key.encode())
        painted = next(t for t in updates if any(probe[:index] in line for line in screen.display[1:-1]))
        echo.append((painted - sent) / 1e6)
    return first, chat, rss, echo


def launch(binary, workspace, fixture, evidence):
    screen = pyte.Screen(COLS, ROWS)
    with tempfile.TemporaryDirectory(dir=workspace.parent) as home:
        data = shutil.copytree(fixture, Path(home) / "data", copy_function=os.link)
        config = Path(home) / "jf.toml"
        config.write_text("[cloudflare]\nenabled = false\n[performance]\nbackground_repair = false\n")
        env = dict(HOME=home, PATH=os.environ["PATH"], TERM="xterm-256color", LANG="C.UTF-8",
                   XDG_DATA_HOME=str(data), JF_CONFIG=str(config), JULIA_NUM_THREADS=os.environ["JULIA_NUM_THREADS"])
        start = monotonic_ns()
        pid, fd = pty.fork()
        if pid == 0:
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
            os.chdir(workspace)
            os.execve(binary, [str(binary)], env)
        try:
            first, chat, rss, echo = measure(pid, fd, screen, fixture.name)
            return dict(first_ms=(first - start) / 1e6, chat_ms=(chat - start) / 1e6,
                        rss_mib=rss / 2**20, echo_ms=echo)
        finally:
            evidence.write_text("\n".join(screen.display))
            os.close(fd)
            os.waitpid(pid, 0)


def summary(samples):
    echo = sorted(t for sample in samples for t in sample["echo_ms"])
    return dict(first_ms=median(s["first_ms"] for s in samples), chat_ms=median(s["chat_ms"] for s in samples),
                rss_mib=median(s["rss_mib"] for s in samples), p95_ms=echo[math.ceil(len(echo) * 0.95) - 1])


def report(output, samples):
    scores = {name: summary(values) for name, values in samples.items()}
    previous = [json.loads(path.read_text())["scores"] for path in (output.parent / "baseline").glob("results.json")]
    growth = POLICY["regression_percent"] / 100
    budget = 1000 / DEFAULTS["terminal"]["fps"]
    checks = []
    rows = ["| Journal | First key (ms) | Notebook (ms) | Echo p95 (ms) | RSS (MiB) | Startup vs prior |",
            "|---|---:|---:|---:|---:|---:|"]
    for name, score in scores.items():
        changes = [score[k] / prior[name][k] - 1 for prior in previous for k in ("first_ms", "chat_ms")]
        change = f"{max(changes):+.1%}" if changes else "Initial baseline"
        rows.append(f"| {name} | {score['first_ms']:.1f} | {score['chat_ms']:.1f} | {score['p95_ms']:.2f} | {score['rss_mib']:.1f} | {change} |")
        checks.extend((score["first_ms"] <= POLICY["launch_ms"], score["p95_ms"] <= budget,
                       all(delta <= growth for delta in changes)))
    delta = scores["archive"]["rss_mib"] / scores["restored"]["rss_mib"] - 1
    checks.append(delta <= growth)
    rows.append(f"| +{POLICY['inactive_mib']} MiB inactive history | | | | {delta:+.1%} | |")
    table = "\n".join(rows) + "\n"
    print(table)
    (output / "table.md").write_text(table)
    (output / "results.json").write_text(json.dumps(dict(policy=POLICY, scores=scores, samples=samples), indent=2))
    return all(checks)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    samples = {name: [] for name in ("empty", "restored", "archive")}
    with tempfile.TemporaryDirectory() as tmp:
        workspace = Path(tmp) / "workspace"
        workspace.mkdir()
        subprocess.run(["julia", "--startup-file=no", f"--project={HERE.parents[1]}", HERE / "fixtures.jl", workspace, tmp], check=True)
        for i in range(POLICY["trials"]):
            for name in samples:
                screen = args.output / f"{name}-{i}.txt"
                samples[name].append(launch(args.app.resolve() / "bin/jf", workspace, Path(tmp) / name, screen))
    return report(args.output, samples)


if __name__ == "__main__":
    exit(not main())
