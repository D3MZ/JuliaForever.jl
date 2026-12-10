"""Same-host startup and terminal benchmarks. No model requests or credentials."""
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

SENTINEL = "benchprobe"
OFFLINE_URL = "http://127.0.0.1:1"
ROWS, COLUMNS = 36, 120
PACKAGES = {
    "Pi": "@earendil-works/pi-coding-agent",
    "DSH": "@deepseek-ai/dsh",
    "Claude Code": "@anthropic-ai/claude-code",
    "Codex": "@openai/codex",
}
RELEASE_TAGS = {
    "Pi": ("earendil-works/pi", "v"),
    "DSH": ("deepseek-ai/deepseek-harness", "dsh-v"),
    "DSH TUI": ("ccch1mneyyy/dsh-TUI", "v"),
    "Claude Code": ("anthropics/claude-code", "v"),
    "Codex": ("openai/codex", "rust-v"),
}

def output(command, **options):
    return subprocess.check_output(command, text=True, timeout=60, **options).strip()

def latest(package):
    version = output(["npm", "view", package + "@latest", "version"])
    assert re.fullmatch(r"\d+\.\d+\.\d+(?:[-.][\w.-]+)?", version), version
    return version

def commit(repository, sha):
    assert re.fullmatch(r"[0-9a-f]{40}", sha), (repository, sha)
    return {"sha": sha, "url": f"https://github.com/{repository}/commit/{sha}"}

def release_commit(name, version):
    repository, prefix = RELEASE_TAGS[name]
    tag = f"refs/tags/{prefix}{version}"
    peeled = tag + "^{}"
    lines = output(["git", "ls-remote", "--exit-code", f"https://github.com/{repository}.git", tag, peeled])
    refs = {ref: sha for sha, ref in map(str.split, lines.splitlines())}
    return commit(repository, refs.get(peeled, refs[tag]))

def setup(command, environment, log, cwd):
    with log.open("ab") as stream:
        stream.write(("\n$ " + " ".join(map(str, command)) + "\n").encode())
        stream.flush()
        subprocess.run(command, env=environment, cwd=cwd, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=600)

def environment(home, workspace):
    home.mkdir()
    workspace.mkdir()
    return {
        "PATH": os.environ["PATH"], "HOME": str(home), "LANG": "en_US.UTF-8" if platform.system() == "Darwin" else "C.UTF-8",
        "TERM": "xterm-256color", "COLORTERM": "truecolor",
        "XDG_CONFIG_HOME": str(home / ".config"),
        "XDG_CACHE_HOME": str(home / ".cache"),
        "XDG_DATA_HOME": str(home / ".local/share"),
        "DISABLE_AUTOUPDATER": "1", "JULIA_NUM_THREADS": "4,1",
        "JULIAFOREVER_MODEL": "benchmark-offline", "NODE_ENV": "production",
    }

def install(name, app, root, log, version, env, workspace):
    if name == "Julia Forever":
        return [str(app / "bin/juliaforever")]
    home = Path(env["HOME"])
    prefix = root / "install"
    prefix.mkdir()
    if name in ("Pi", "DSH"):
        setup(["npm", "install", "--prefix", str(prefix), "--save-exact",
               PACKAGES[name] + "@" + version], env, log, workspace)
        runtime = str(Path(shutil.which("node")).resolve())
        cli = (prefix / "node_modules/.bin" / ("pi" if name == "Pi" else "dsh")).resolve(strict=True)
        shutil.copy(prefix / "package-lock.json", log.with_suffix(".package-lock.json"))
        return [runtime, str(cli)]
    installer = root / "install.sh"
    if name == "Claude Code":
        setup(["curl", "-fsSL", "https://claude.ai/install.sh", "-o", str(installer)], env, log, workspace)
        setup(["bash", str(installer), version], env, log, workspace)
        return [str((home / ".local/bin/claude").resolve(strict=True))]
    setup(["curl", "-fsSL", "https://chatgpt.com/codex/install.sh", "-o", str(installer)], env, log, workspace)
    env.update(CODEX_INSTALL_DIR=str(prefix), CODEX_HOME=str(home / ".codex"), CODEX_NON_INTERACTIVE="1")
    setup(["sh", str(installer), "--release", version], env, log, workspace)
    return [str((prefix / "codex").resolve(strict=True))]

def session(name, command, env, workspace, log):
    home = Path(env["HOME"])
    if name == "Julia Forever":
        # Measure the composer directly, not time spent waiting at the title.
        config = home / "jf.toml"
        config.write_text("[intro]\nenabled = false\n")
        env["JF_CONFIG"] = str(config)
    if name == "DSH":
        plugin = "@deepseek-harness-tui/dsh-tui"
        version = latest(plugin)
        setup(command + ["plugin", "--profile", "dsh-tui", "add", plugin + "@" + version], env, log, workspace)
        profile = home / ".dsh/profiles/dsh-tui"
        installed = json.loads((profile / "node_modules" / plugin / "package.json").read_text())
        assert installed["version"] == version
        lock = profile / "pnpm-lock.yaml"
        if lock.exists():
            shutil.copy(lock, log.with_suffix(".pnpm-lock.yaml"))
        prefs = home / ".dsh-tui"
        prefs.mkdir(exist_ok=True)
        (prefs / "onboarding.json").write_text(json.dumps({"completed": True, "version": 1}))
        env["DSH_TUI_WORKSPACE_TARGET"] = str(workspace)
        return command + ["--profile", "dsh-tui"], version
    if name == "Claude Code":
        # Use the supported gateway path with a placeholder, never a real key.
        env.update(ANTHROPIC_BASE_URL=OFFLINE_URL, ANTHROPIC_AUTH_TOKEN="benchmark-offline",
                   CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1")
        (home / ".claude.json").write_text(json.dumps({
            "theme": "auto", "hasCompletedOnboarding": True,
            "projects": {str(workspace): {"hasTrustDialogAccepted": True}},
        }))
    if name == "Codex":
        config = Path(env["CODEX_HOME"]) / "config.toml"
        config.parent.mkdir(exist_ok=True)
        config.write_text(f'''model = "gpt-5.4"
model_provider = "benchmark"
check_for_update_on_startup = false

[model_providers.benchmark]
name = "Benchmark"
base_url = "{OFFLINE_URL}/v1"
wire_api = "responses"
requires_openai_auth = false

[projects.{json.dumps(str(workspace))}]
trust_level = "trusted"
''')
        # Include the app server in each sample, with no shared daemon to reuse.
        return command + ["--no-daemon"], None
    return command, None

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
        status = process.wait()
        elapsed = (time.perf_counter_ns() - start) / 1e6
        if status != 0:
            raise RuntimeError("version command exited " + str(status))
        return {"milliseconds": elapsed}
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

# Look for the normal composer, then verify it accepts and removes text.
# No Enter is sent, so the benchmark never requests inference.
READY = {
    "Julia Forever": r"(?m)^(?:\[main\]|Julia Forever)[\s\S]*^ *❯",
    "Pi": r"/ commands[\s\S]*─{10}",
    "DSH": r"(?m)^ *│ *❯[^\n]*\n[\s\S]*dsh-tui v\d",
    "Claude Code": r"(?m)Claude Code v\d[\s\S]*^ *❯",
    "Codex": r"(?m)OpenAI Codex \(v\d[^)\n]*\) *\n[^\n]*\bworkspace\b[\s\S]*^ *›",
}
ONBOARDING = re.compile(r"(?i)(Welcome to dsh-TUI\s+Step|Choose the text style|"
                        r"Choose how you want to use Codex|Sign in with ChatGPT|"
                        r"Do you trust (the files|this folder)|Accessing workspace)")

def terminal(name, command, environment, workspace, screenpath):
    screen = pyte.Screen(COLUMNS, ROWS)
    stream = pyte.ByteStream(screen)
    first, erased, idle = None, False, None
    display = ""
    start = time.monotonic()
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
        while time.monotonic() - start < 15:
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
            if not re.search(READY[name], display) or ONBOARDING.search(display):
                idle = None
                continue
            now = time.monotonic()
            if first is None and not termios.tcgetattr(descriptor)[3] & termios.ECHO:
                # A PTY's kernel echo alone must not satisfy the readiness test.
                first = (now - start) * 1000
                os.write(descriptor, SENTINEL.encode())
            elif first is not None and not erased and SENTINEL in display:
                os.write(descriptor, b"\x7f" * len(SENTINEL))
                erased = True
            elif erased and SENTINEL not in display:
                if idle is None:
                    idle = now
                elif now - idle >= 2:
                    return {"first_paint_ms": first, "rss_bytes": rss(pid)}
        return {"error": "No verified input-ready terminal", "paint_seen": first is not None, "input_seen": erased}
    except (OSError, psutil.Error) as error:
        return {"error": str(error)}
    finally:
        try:
            os.killpg(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        finally:
            os.close(descriptor)
            os.waitpid(pid, 0)
            screenpath.write_text("\n".join(screen.display))

def med(trials, key):
    values = [trial[key] for trial in trials if key in trial]
    # A partial sample is not a comparable median.
    return statistics.median(values) if values and len(values) == len(trials) else None

def formatted(value, divisor, unit):
    return "—" if value is None else f"{value / divisor:,.2f} {unit}"

def table(results):
    lines = ["| Agent | Commit | Cold start | First TUI paint | Session RSS |",
             "|---|---|---:|---:|---:|"]
    for row in results:
        name = row["name"]
        title = "**Julia Forever**" if name == "Julia Forever" else f"[{name}](https://www.npmjs.com/package/{PACKAGES[name]})"
        commits = " / ".join(f"[`{ref['sha'][:7]}`]({ref['url']})" for ref in row.get("commits", []))
        coldtrials, tuitrials = row.get("cold", []), row.get("tui", [])
        values = [formatted(med(coldtrials, "milliseconds"), 1, "ms"),
                  formatted(med(tuitrials, "first_paint_ms"), 1, "ms"),
                  formatted(med(tuitrials, "rss_bytes"), 2**20, "MiB")]
        lines.append("| " + " | ".join([title, commits or "—", *values]) + " |")
    return "\n".join(lines) + "\n"

def run(name, app, outputdir, directory, count, source):
    root = directory / name.lower().replace(" ", "-")
    root.mkdir()
    log = outputdir / (root.name + ".setup.log")
    workspace = root / "workspace"
    env = environment(root / "home", workspace)
    row = {"name": name}
    try:
        version = output([str(app / "bin/juliaforever"), "--version"]) if name == "Julia Forever" else latest(PACKAGES[name])
        row["version"] = version
        command = install(name, app, root, log, version, env, workspace)
        row["version_argv"] = command + ["--version"]
        actual = output(row["version_argv"], env=env, cwd=workspace, stderr=subprocess.STDOUT)
        assert re.search(r"(?<![\w.-])" + re.escape(version) + r"(?![\w.-])", actual), (version, actual)
        row["actual_version_output"] = actual
        row["cold"] = [cold(command, env, workspace) for _ in range(count)]
        tui, tui_version = session(name, command, env, workspace, log)
        row["tui_argv"] = tui
        if tui_version:
            row["tui_version"] = tui_version
        warm = terminal(name, tui, env, workspace, outputdir / (root.name + ".warm.txt"))
        row["tui_warmup"] = warm
        if "error" not in warm:
            row["tui"] = [terminal(name, tui, env, workspace, outputdir / f"{root.name}.{index}.screen.txt")
                          for index in range(count)]
        if name == "Julia Forever":
            row["commits"] = [commit(os.environ.get("GITHUB_REPOSITORY", "D3MZ/JuliaForever.jl"), source)]
        else:
            row["commits"] = [release_commit(name, version)]
            if tui_version:
                row["commits"].append(release_commit("DSH TUI", tui_version))
    except Exception as error:
        row["error"] = str(error)
    return row

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--trials", type=int, default=10)
    arguments = parser.parse_args()
    if arguments.trials < 1:
        parser.error("--trials must be positive")
    app, outputdir = arguments.app.resolve(), arguments.output.resolve()
    outputdir.mkdir(parents=True, exist_ok=True)
    metadata = {
        "source": os.environ.get("GITHUB_SHA") or output(["git", "rev-parse", "HEAD"]),
        "platform": platform.platform(),
        "cpu": output(["sysctl", "-n", "machdep.cpu.brand_string"] if platform.system() == "Darwin" else ["lscpu"]),
        "node": output(["node", "--version"]), "julia": output(["julia", "--version"]),
        "trials": arguments.trials,
    }
    with tempfile.TemporaryDirectory(prefix="harness-benchmark-") as temporary:
        directory = Path(temporary).resolve()
        results = []
        for name in ["Julia Forever", *PACKAGES]:
            row = run(name, app, outputdir, directory, arguments.trials, metadata["source"])
            results.append(row)
            print(json.dumps(row), flush=True)
            (outputdir / "table.md").write_text(table(results))
            (outputdir / "results.json").write_text(json.dumps(dict(metadata, results=results), indent=2))
        incomplete = [row["name"] for row in results
                      if not ("error" not in row and len(row["commits"]) == (2 if row["name"] == "DSH" else 1)
                              and len(row.get("cold", [])) == len(row.get("tui", [])) == arguments.trials
                              and med(row["cold"], "milliseconds") is not None
                              and med(row["tui"], "first_paint_ms") is not None
                              and med(row["tui"], "rss_bytes") is not None)]
        if incomplete:
            raise SystemExit("Incomplete benchmark for " + ", ".join(incomplete) + "; see artifacts")

if __name__ == "__main__":
    main()
