"""Same-host Linux startup and terminal benchmarks. No model requests or credentials."""
import argparse
import errno
import fcntl
import json
import os
from pathlib import Path
import platform
import pty
import re
import select
import shutil
import signal
import statistics
import struct
import subprocess
import tempfile
import termios
import time

import psutil
import pyte

SENTINEL = "benchmarkinput4729"
ROWS, COLUMNS = 36, 120
PACKAGES = {
    "Pi": "@earendil-works/pi-coding-agent",
    "DSH": "@deepseek-ai/dsh",
    "Claude Code": "@anthropic-ai/claude-code",
    "Codex": "@openai/codex",
}
LINKS = {
    "Pi": "https://www.npmjs.com/package/@earendil-works/pi-coding-agent",
    "DSH": "https://www.npmjs.com/package/@deepseek-ai/dsh",
    "Claude Code": "https://www.npmjs.com/package/@anthropic-ai/claude-code",
    "Codex": "https://www.npmjs.com/package/@openai/codex",
}

def output(command, **options):
    return subprocess.check_output(command, text=True, timeout=60, **options).strip()

def latest(package):
    version = output(["npm", "view", package + "@latest", "version"])
    assert re.fullmatch(r"\d+\.\d+\.\d+(?:[-.][\w.-]+)?", version), version
    return version

def setup(command, environment, log, cwd):
    with log.open("ab") as stream:
        stream.write(("\n$ " + " ".join(map(str, command)) + "\n").encode())
        subprocess.run(command, env=environment, cwd=cwd, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=600)

def environment(home, workspace):
    home.mkdir()
    workspace.mkdir()
    return {
        "PATH": os.environ["PATH"], "HOME": str(home), "LANG": "C.UTF-8",
        "TERM": "xterm-256color", "COLORTERM": "truecolor",
        "XDG_CONFIG_HOME": str(home / ".config"),
        "XDG_CACHE_HOME": str(home / ".cache"),
        "XDG_DATA_HOME": str(home / ".local/share"),
        "DISABLE_AUTOUPDATER": "1", "JULIA_NUM_THREADS": "4,1",
        "JULIAFOREVER_MODEL": "benchmark-offline", "NODE_ENV": "production",
    }

def payload(paths):
    # GNU du counts hard-linked files once and reports apparent bytes.
    return sum(int(line.split("\t", 1)[0]) for line in
               output(["du", "-sb", *map(str, paths)]).splitlines())

def prepare(name, app, root, log, version, environment, workspace):
    home = Path(environment["HOME"])
    prefix = root / "install"
    prefix.mkdir()
    if name == "Julia Forever":
        command = [str(app / "bin/juliaforever")]
        return command, command, [app], version, ""
    if name in ("Pi", "DSH"):
        package = PACKAGES[name]
        setup(["npm", "install", "--prefix", str(prefix), "--save-exact",
               package + "@" + version], environment, log, workspace)
        runtime = str(Path(shutil.which("node")).resolve())
        cli = str((prefix / "node_modules/.bin" / ("pi" if name == "Pi" else "dsh")).resolve())
        command = [runtime, cli]
        paths = [prefix, Path(runtime)]
        shutil.copy(prefix / "package-lock.json", log.with_suffix(".package-lock.json"))
        if name == "Pi":
            return command, command, paths, version, ""
        plugin = "@deepseek-harness-tui/dsh-tui"
        try:
            pluginversion = latest(plugin)
            setup(command + ["plugin", "--profile", "dsh-tui", "add", plugin + "@" + pluginversion],
                  environment, log, workspace)
            profile = home / ".dsh/profiles/dsh-tui"
            installed = json.loads((profile / "node_modules" / plugin / "package.json").read_text())
            assert installed["version"] == pluginversion
            paths.append(profile)
            lock = profile / "pnpm-lock.yaml"
            if lock.exists():
                shutil.copy(lock, log.with_suffix(".pnpm-lock.yaml"))
            return command, command + ["--profile", "dsh-tui"], paths, version + " / TUI " + pluginversion, ""
        except Exception as error:
            return command, None, paths, version, "DSH TUI installation failed: " + str(error)
    installer = root / "install.sh"
    url = ("https://claude.ai/install.sh" if name == "Claude Code"
           else "https://chatgpt.com/codex/install.sh")
    setup(["curl", "-fsSL", url, "-o", str(installer)], environment, log, workspace)
    if name == "Claude Code":
        setup(["bash", str(installer), version], environment, log, workspace)
        executable = (home / ".local/bin/claude").resolve(strict=True)
        return [str(executable)], [str(executable)], [executable], version, ""
    environment["CODEX_INSTALL_DIR"] = str(prefix)
    environment["CODEX_HOME"] = str(home / ".codex")
    environment["CODEX_NON_INTERACTIVE"] = "1"
    setup(["sh", str(installer), "--release", version], environment, log, workspace)
    executable = (prefix / "codex").resolve(strict=True)
    release = home / ".codex/packages/standalone/current"
    paths = [release.resolve(strict=True)] if release.exists() else [executable.parent]
    return [str(executable)], [str(executable)], paths, version, ""

def alarm_handler(signum, frame):
    raise TimeoutError("version invocation exceeded 30 seconds")

def cold(command, environment, workspace):
    signal.signal(signal.SIGALRM, alarm_handler)
    start = time.perf_counter_ns()
    process = subprocess.Popen(command + ["--version"], env=environment,
                               cwd=workspace, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        signal.alarm(30)
        _, status, usage = os.wait4(process.pid, 0)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        process.returncode = os.waitstatus_to_exitcode(status)
        if process.returncode != 0:
            raise RuntimeError("version command exited " + str(process.returncode))
        return {"milliseconds": elapsed, "rss_bytes": usage.ru_maxrss * 1024}
    finally:
        signal.alarm(0)
        if process.returncode is None:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()

def rss(pid):
    parent = psutil.Process(pid)
    sizes = []
    for process in [parent, *parent.children(recursive=True)]:
        try:
            sizes.append(process.memory_info().rss)
        except psutil.NoSuchProcess:
            pass
    return sum(sizes)

# Require agent-specific ready-screen evidence as well as an echoed application
# input sentinel. No Enter is sent, so the benchmark never requests inference.
READY = {
    "Julia Forever": r"Julia Forever[\s\S]*(?:❯|Message)",
    "Pi": r"(?i)(pi v?\d|/help|/settings|/model)",
    "DSH": r"(?i)(/help|/model|/settings|DeepSeek)",
    "Claude Code": r"(?i)(Claude Code[\s\S]*(\? for shortcuts|/help))",
    "Codex": r"(?i)(Codex[\s\S]*(\? for shortcuts|/help|context left))",
}
ONBOARDING = re.compile(r"(?i)(choose (a|your) theme|select (a|your) theme|"
                        r"select (a|your) login method|sign in with chatgpt|"
                        r"do you trust (the files|this folder)|select authentication method|"
                        r"choose (a|your) provider|select (a|your) provider)")

def terminal(name, command, environment, workspace, screenpath):
    screen = pyte.Screen(COLUMNS, ROWS)
    stream = pyte.ByteStream(screen)
    first, sent, ready, idle = None, False, False, None
    start = time.perf_counter_ns()
    pid, descriptor = pty.fork()
    if pid == 0:
        try:
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLUMNS, 0, 0))
            os.chdir(workspace)
            os.execvpe(command[0], command, environment)
        except Exception:
            os._exit(127)
    try:
        fcntl.ioctl(descriptor, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLUMNS, 0, 0))
        while (time.perf_counter_ns() - start) / 1e9 < 15:
            if select.select([descriptor], [], [], 0.01)[0]:
                try:
                    data = os.read(descriptor, 65536)
                except OSError as error:
                    if error.errno == errno.EIO:
                        break
                    raise
                if not data:
                    break
                stream.feed(data)
            display = "\n".join(screen.display)
            elapsed = (time.perf_counter_ns() - start) / 1e6
            if first is None and re.search(READY[name], display) and not ONBOARDING.search(display):
                first = elapsed
            if not sent and re.search(READY[name], display) and not ONBOARDING.search(display):
                # A PTY's kernel echo alone must not satisfy the readiness test.
                if not termios.tcgetattr(descriptor)[3] & termios.ECHO:
                    os.write(descriptor, SENTINEL.encode())
                    sent = True
            if sent and not ready and SENTINEL in display and not ONBOARDING.search(display):
                os.write(descriptor, b"\x7f" * len(SENTINEL))
                ready = True
                idle = time.monotonic() + 2
            if ready and time.monotonic() >= idle and SENTINEL not in display:
                return {"first_paint_ms": first, "rss_bytes": rss(pid)}
        return {"error": "No verified input-ready terminal within 15 seconds"}
    except (OSError, psutil.Error) as error:
        return {"error": str(error)}
    finally:
        screenpath.write_text("\n".join(screen.display))
        os.close(descriptor)
        try:
            os.killpg(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os.waitpid(pid, 0)

def med(trials, key):
    values = [trial[key] for trial in trials if key in trial]
    # A partial sample is not a comparable median.
    return statistics.median(values) if values and len(values) == len(trials) else None

def formatted(value, divisor, unit):
    return "—" if value is None else f"{value / divisor:,.2f} {unit}"

def table(results):
    lines = ["| Agent | Version | On-disk payload | Cold start | Cold-start RSS | First TUI paint | Session RSS |",
             "|---|---|---:|---:|---:|---:|---:|"]
    for row in results:
        name = row["name"]
        title = "**Julia Forever**" if name == "Julia Forever" else f"[{name}]({LINKS[name]})"
        coldtrials, tuitrials = row.get("cold", []), row.get("tui", [])
        values = [formatted(row.get("payload_bytes"), 2**20, "MiB"),
                  formatted(med(coldtrials, "milliseconds"), 1, "ms"),
                  formatted(med(coldtrials, "rss_bytes"), 2**20, "MiB"),
                  formatted(med(tuitrials, "first_paint_ms"), 1, "ms"),
                  formatted(med(tuitrials, "rss_bytes"), 2**20, "MiB")]
        lines.append("| " + " | ".join([title, row.get("version", "—"), *values]) + " |")
    return "\n".join(lines) + "\n"

def run(name, app, outputdir, directory, count):
    root = directory / name.lower().replace(" ", "-")
    root.mkdir()
    log = outputdir / (root.name + ".setup.log")
    workspace = root / "workspace"
    env = environment(root / "home", workspace)
    row = {"name": name}
    try:
        version = output([str(app / "bin/juliaforever"), "--version"]) if name == "Julia Forever" else latest(PACKAGES[name])
        row["version"] = version
        command, tui, paths, label, issue = prepare(name, app, root, log, version, env, workspace)
        row.update(version=label, version_argv=command + ["--version"], tui_argv=tui, setup_issue=issue)
        actual = output(command + ["--version"], env=env, cwd=workspace, stderr=subprocess.STDOUT)
        assert version in actual, (version, actual)
        row["actual_version_output"] = actual
        row["payload_bytes"] = payload(paths)
        # One unrecorded invocation primes filesystem cache.
        cold(command, env, workspace)
        row["cold"] = [cold(command, env, workspace) for _ in range(count)]
        if tui:
            # Prime application-side setup outside the timed runs. If there is
            # no usable session, retain the evidence rather than invent metrics.
            warm = terminal(name, tui, env, workspace, outputdir / (root.name + ".warm.txt"))
            row["tui_warmup"] = warm
            if "error" not in warm:
                row["tui"] = [terminal(name, tui, env, workspace,
                                       outputdir / f"{root.name}.{index}.screen.txt")
                              for index in range(count)]
        row["payload_bytes"] = payload(paths)
    except Exception as error:
        row["error"] = str(error)
    return row

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--trials", type=int, default=10)
    arguments = parser.parse_args()
    app, outputdir = arguments.app.resolve(), arguments.output.resolve()
    outputdir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="harness-benchmark-") as temporary:
        results = []
        for name in ["Julia Forever", *PACKAGES]:
            row = run(name, app, outputdir, Path(temporary), arguments.trials)
            results.append(row)
            print(json.dumps(row), flush=True)
            (outputdir / "table.md").write_text(table(results))
            (outputdir / "results.json").write_text(json.dumps({
                "source": os.environ.get("GITHUB_SHA", output(["git", "rev-parse", "HEAD"])),
                "platform": platform.platform(), "cpu": output(["lscpu"]),
                "node": output(["node", "--version"]),
                "julia": output(["julia", "--version"]),
                "trials": arguments.trials, "results": results,
            }, indent=2))
        assert len(results[0].get("cold", [])) == arguments.trials and med(results[0]["cold"], "milliseconds") is not None, "Compiled app did not complete the version benchmark"
        assert len(results[0].get("tui", [])) == arguments.trials and med(results[0]["tui"], "first_paint_ms") is not None, "Compiled app did not complete the interactive benchmark"

if __name__ == "__main__":
    main()
