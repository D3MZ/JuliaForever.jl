"""Exercise the real Julia web plugin and publish reproducible browser evidence.

Screenshots are execution evidence. Functional and layout assertions are regression
checks; this script does not claim cross-platform pixel-baseline comparisons.
"""

import argparse
import contextlib
import hashlib
import html
import importlib.metadata
import json
import os
import pathlib
import platform
import shutil
import subprocess
import tempfile
import time
import urllib.request

from playwright.sync_api import expect, sync_playwright


REPOSITORY = pathlib.Path(__file__).resolve().parents[1]
REPLY = "Interface state stays in the host."


def readjson(url):
    with urllib.request.urlopen(url, timeout=30) as response:
        return json.load(response)


@contextlib.contextmanager
def fixture(arguments, output):
    if arguments.url:
        yield {"url": arguments.url.rstrip("/"), "control": arguments.control_url, "provider": "externally-launched-fixture"}
        return
    executable = shutil.which(arguments.julia) or arguments.julia
    with tempfile.TemporaryDirectory(prefix="julia-web-evidence-") as directory, (output / "server.log").open("w") as logfile:
        readyfile = pathlib.Path(directory) / "ready.json"
        command = [executable, "--project", "--threads=4,1", "--color=no", "examples/webevidence.jl", str(readyfile)]
        process = subprocess.Popen(command, cwd=REPOSITORY, stdout=logfile, stderr=subprocess.STDOUT)
        started = time.monotonic()
        server = {}
        try:
            while not readyfile.exists():
                assert process.poll() is None, f"Julia fixture exited with {process.returncode}; see {output / 'server.log'}"
                assert time.monotonic() - started < arguments.startup_timeout, f"Julia fixture startup exceeded {arguments.startup_timeout}s; see server.log"
                time.sleep(0.1)
            server = json.loads(readyfile.read_text())
            server["process_ready_seconds"] = time.monotonic() - started
            server["launch"] = command
            readjson(server["url"] + "/state")
            server["http_ready_seconds"] = time.monotonic() - started
            yield server
        finally:
            if process.poll() is None and server.get("control"):
                with contextlib.suppress(OSError):
                    request = urllib.request.Request(server["control"] + "/shutdown", method="POST")
                    urllib.request.urlopen(request, timeout=5).close()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


class Evidence:
    def __init__(self, browser, server, output):
        self.browser = browser
        self.server = server
        self.output = output
        self.checks = []
        self.screenshots = []
        self.consoleerrors = []
        self.pageerrors = []
        self.responses = []
        self.measurements = []

    def page(self, viewport, **options):
        context = self.browser.new_context(viewport=viewport, device_scale_factor=1, reduced_motion="reduce", **options)
        page = context.new_page()
        page.set_default_timeout(15000)
        page.on("pageerror", lambda error: self.pageerrors.append(str(error)))
        page.on("console", lambda message: self.consoleerrors.append(message.text) if message.type == "error" else None)
        page.on("response", lambda response: self.responses.append({"url": response.url, "status": response.status}) if response.url.startswith(self.server["url"]) else None)
        page.goto(self.server["url"], wait_until="domcontentloaded")
        expect(page.get_by_role("textbox", name="Message", exact=True)).to_be_visible()
        expect(page.locator("#connection-label")).to_have_text("Connected")
        return page

    def state(self, page):
        selected = page.locator('[data-session][aria-current="true"]').get_attribute("data-session")
        response = page.request.get(self.server["url"] + "/state", headers={"X-JuliaForever-Session": selected})
        assert response.ok, f"State endpoint returned {response.status}"
        return response.json()

    def catalogue(self, page):
        response = page.request.get(self.server["url"] + "/components")
        assert response.ok, f"Component endpoint returned {response.status}"
        return response.json()

    def check(self, name, detail):
        self.checks.append({"name": name, "passed": True, "detail": detail})
        print(f"PASS {name}", flush=True)

    def layout(self, page):
        measured = page.evaluate("""() => ({
            viewport: {width: innerWidth, height: innerHeight},
            document: {width: document.documentElement.scrollWidth, height: document.documentElement.scrollHeight},
            body: {width: document.body.scrollWidth, height: document.body.scrollHeight}
        })""")
        assert measured["document"]["width"] <= measured["viewport"]["width"] + 1, f"Document overflows horizontally: {measured}"
        assert measured["body"]["width"] <= measured["viewport"]["width"] + 1, f"Body overflows horizontally: {measured}"
        assert measured["document"]["height"] <= measured["viewport"]["height"] + 1, f"Document overflows vertically: {measured}"
        assert measured["body"]["height"] <= measured["viewport"]["height"] + 1, f"Body overflows vertically: {measured}"
        return measured

    def touchgeometry(self, page, selectors):
        for selector in selectors:
            target = page.locator(selector)
            expect(target).to_be_visible()
            bounds = target.bounding_box()
            assert bounds["width"] >= 44 and bounds["height"] >= 44, f"Primary mobile target is smaller than the 44 CSS pixel design criterion: {selector} {bounds}"
            assert bounds["y"] >= 0 and bounds["y"] + bounds["height"] <= page.viewport_size["height"] + 1, f"Mobile target lies outside the viewport: {selector} {bounds}"
            self.measurements.append({"name": "mobile_target_css_pixels", "selector": selector, "bounds": bounds, "method": "Playwright bounding_box of the real DOM target; 44 CSS pixels is the chosen interface design criterion, not a performance result."})

    def capture(self, page, name, description):
        page.evaluate("document.fonts.ready")
        page.mouse.move(0, 0)
        measured = self.layout(page)
        state = self.state(page)
        filename = name + ".png"
        path = self.output / filename
        page.screenshot(path=str(path), full_page=True, animations="disabled")
        snapshot = {
            "file": filename,
            "description": description,
            "url": page.url,
            "title": page.title(),
            "viewport": measured["viewport"],
            "layout": measured,
            "browser": self.browser.version,
            "active_session": state.get("active"),
            "generation": state.get("generation"),
            "component_count": len(state["components"]),
            "enabled_count": sum(component["enabled"] for component in state["components"]),
            "state_sha256": hashlib.sha256(json.dumps(state, sort_keys=True).encode()).hexdigest(),
            "image_sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        }
        self.screenshots.append(snapshot)
        (self.output / (name + ".json")).write_text(json.dumps({"capture": snapshot, "state": state}, indent=2) + "\n")
        print(f"Captured {filename} ({measured['viewport']['width']} × {measured['viewport']['height']})", flush=True)

    def send(self, page, message):
        composer = page.get_by_role("textbox", name="Message", exact=True)
        composer.fill(message)
        page.get_by_role("button", name="Send message", exact=True).click()

    def opencomponents(self, page):
        page.locator("#mobile-components" if page.viewport_size["width"] < 760 else "#components-button").click()
        expect(page.get_by_role("searchbox", name="Search components", exact=True)).to_be_visible()

    def closeoverlay(self, page):
        page.keyboard.press("Escape")
        expect(page.locator("dialog[open]")).to_have_count(0)
        expect(page.locator("#sidebar")).not_to_have_attribute("data-open", "true")
        expect(page.get_by_role("textbox", name="Message", exact=True)).to_be_visible()

    def release(self, page, name):
        assert self.server.get("control"), "The gated provider scenarios require --control-url when --url is supplied"
        response = page.request.post(self.server["control"] + "/" + name)
        assert response.ok, f"Fixture release returned {response.status}"

    def run(self):
        desktop = self.page({"width": 1440, "height": 960})
        self.capture(desktop, "empty-state", "Initial session served by the Julia web component.")

        composer = desktop.get_by_role("textbox", name="Message", exact=True)
        composer.fill("Review the web component.")
        composer.press("Shift+Enter")
        composer.type("Keep the terminal independent.")
        expect(composer).to_have_value("Review the web component.\nKeep the terminal independent.")
        composer.press("Enter")
        expect(desktop.get_by_text(REPLY, exact=False)).to_be_visible()
        expect(composer).to_have_value("")
        state = self.state(desktop)
        assert any("Keep the terminal independent." in str(event.get("content", "")) for session in state["sessions"] for event in session["events"])
        self.check("Conversation and keyboard submission", "Shift+Enter retained a newline; Enter submitted to the actual Julia host; committed history and response appeared in the browser.")
        self.capture(desktop, "desktop-chat", "Desktop conversation produced by the deterministic provider through the real host.")

        initial = self.catalogue(desktop)
        self.opencomponents(desktop)
        expect(desktop.locator("[data-component]")).to_have_count(len(initial["components"]))
        self.capture(desktop, "components", "Automatically discovered component catalogue from the live runtime.")
        search = desktop.get_by_role("searchbox", name="Search components", exact=True)
        search.fill("shell")
        shellswitch = desktop.locator('[data-component="shell"]').get_by_role("switch")
        expect(shellswitch).to_have_attribute("aria-checked", "true")
        togglestart = time.perf_counter()
        shellswitch.click()
        expect(shellswitch).to_have_attribute("aria-checked", "false")
        self.measurements.append({"name": "toggle_to_confirmed_browser_state_ms", "value": (time.perf_counter() - togglestart) * 1000, "method": "Python monotonic time around Playwright click and confirmed aria-checked; includes browser automation and HTTP overhead, one sample."})
        changed = self.catalogue(desktop)
        before = {component["id"]: component["enabled"] for component in initial["components"]}
        after = {component["id"]: component["enabled"] for component in changed["components"]}
        assert after["shell"] is False
        assert {name: value for name, value in before.items() if name != "shell"} == {name: value for name, value in after.items() if name != "shell"}, "Toggling shell changed another component"
        self.check("Independent component toggle", "The Shell switch changed the backend component state; every other component retained its previous enabled value.")
        self.capture(desktop, "components-filtered", "Search and confirmed disabled Shell component.")
        desktop.reload(wait_until="domcontentloaded")
        self.opencomponents(desktop)
        desktop.get_by_role("searchbox", name="Search components", exact=True).fill("shell")
        expect(desktop.locator('[data-component="shell"]').get_by_role("switch")).to_have_attribute("aria-checked", "false")
        self.check("Toggle survives page reload", "The disabled state was read back from the Julia controller after a complete browser reload.")
        desktop.locator('[data-component="shell"]').get_by_role("switch").click()
        expect(desktop.locator('[data-component="shell"]').get_by_role("switch")).to_have_attribute("aria-checked", "true")
        self.closeoverlay(desktop)

        self.send(desktop, "Register a component")
        expect(desktop.get_by_text("Inspection is available in Components.", exact=False)).to_be_visible()
        self.opencomponents(desktop)
        desktop.get_by_role("searchbox", name="Search components", exact=True).fill("Inspection")
        expect(desktop.locator('[data-component="inspector"]')).to_be_visible()
        discovered = self.catalogue(desktop)
        assert "inspector" not in before
        assert any(component["id"] == "inspector" and component["enabled"] for component in discovered["components"])
        assert len(discovered["components"]) == len(initial["components"]) + 1
        assert discovered["generation"] > initial["generation"]
        self.check("Live component discovery", "An actual ToolRequests/ToolsCompleted sequence sent a registration request to the fixture's registry-owning task; the new component appeared without rebuilding or reloading the frontend.")
        self.capture(desktop, "components-discovered", "Inspection registered during the session and discovered in the live catalogue.")
        self.closeoverlay(desktop)

        self.send(desktop, "Stream a response")
        expect(desktop.get_by_text("Streaming from an independent Julia task.", exact=False)).to_be_visible()
        expect(desktop.get_by_role("button", name="Stop run", exact=True)).to_be_visible()
        composer.fill("Draft remains editable during streaming.")
        expect(composer).to_have_value("Draft remains editable during streaming.")
        self.opencomponents(desktop)
        self.closeoverlay(desktop)
        self.capture(desktop, "streaming", "A provider task is blocked on a channel while the browser remains usable.")
        desktop.reload(wait_until="domcontentloaded")
        expect(desktop.locator("#connection-label")).to_have_text("Connected")
        expect(desktop.get_by_text("Streaming from an independent Julia task.", exact=False)).to_be_visible()
        expect(desktop.get_by_role("button", name="Stop run", exact=True)).to_be_visible()
        self.check("Streaming state survives reload", "Reloading while the provider remained blocked restored its existing text delta from the real server snapshot without waiting for a new token.")
        self.release(desktop, "stream")
        expect(desktop.get_by_text("Streaming completed through the host event feed.", exact=False)).to_be_visible()
        composer.fill("")
        self.check("Streaming remains interactive", "While a Julia provider waited on a channel, streamed text appeared, the draft accepted input, the catalogue opened, and the final event completed the transcript.")

        self.send(desktop, "Coordinate a review")
        expect(desktop.get_by_text("The component review is running in its own session.", exact=False)).to_be_visible()
        childbutton = desktop.locator('[data-session="component-review"]')
        expect(childbutton).to_be_visible()
        childbutton.click()
        expect(desktop.get_by_text("Checking component boundaries in the child session.", exact=False)).to_be_visible()
        assert self.state(desktop)["active"] == "component-review"
        self.capture(desktop, "child-session", "The selected child session continues after its parent response completes.")
        self.release(desktop, "child")
        expect(desktop.get_by_text("The child review completed independently.", exact=False)).to_be_visible()
        desktop.reload(wait_until="domcontentloaded")
        expect(desktop.get_by_text("The child review completed independently.", exact=False)).to_be_visible()
        assert self.state(desktop)["active"] == "component-review"
        self.check("Child session observation", "The web feed discovered a late child, displayed its live delta and completion after the parent finished, and retained the selected child across a browser reload.")

        composer.focus()
        desktop.keyboard.press("Control+k")
        expect(desktop.get_by_role("dialog", name="Commands", exact=True)).to_be_visible()
        self.capture(desktop, "command-palette", "Keyboard command palette over the completed child session.")
        self.closeoverlay(desktop)
        expect(composer).to_be_focused()
        self.check("Keyboard overlay focus", "Control+K opened the command palette; Escape closed it and restored focus to the composer.")

        self.send(desktop, "/help")
        expect(desktop.locator("#toast")).to_contain_text("/switch NAME")
        self.check("Command results survive view refresh", "The acknowledged /help command's status notice remained visible when the browser refreshed its Julia-rendered view.")

        mobile = self.page({"width": 390, "height": 844}, is_mobile=True, has_touch=True)
        assert self.state(mobile)["active"] == "main"
        childhistory = next(session["events"] for session in self.state(desktop)["sessions"] if session["id"] == "component-review")
        self.send(mobile, "Keep this browser in its own session.")
        expect(mobile.get_by_text("Keep this browser in its own session.", exact=True)).to_be_visible()
        expect(mobile.locator("#run-status")).to_have_text("Complete")
        independent = self.state(mobile)
        assert any(event.get("content") == "Keep this browser in its own session." for session in independent["sessions"] if session["id"] == "main" for event in session["events"])
        assert next(session["events"] for session in independent["sessions"] if session["id"] == "component-review") == childhistory
        assert self.state(desktop)["active"] == "component-review"
        self.check("Browser session isolation", "A second browser submitted into main while the first stayed on component-review; the child's committed history remained identical.")
        mobile.get_by_role("button", name="Open sessions", exact=True).click()
        mobile.locator('[data-session="component-review"]').click()
        expect(mobile.get_by_text("The child review completed independently.", exact=False)).to_be_visible()
        self.touchgeometry(mobile, ("#open-sidebar", "#mobile-components", "#send-button"))
        self.capture(mobile, "mobile-chat", "Mobile viewport of the same completed host session.")
        mobile.get_by_role("button", name="Open sessions", exact=True).click()
        expect(mobile.locator('[data-session="component-review"]')).to_be_visible()
        self.touchgeometry(mobile, ("#new-session",))
        self.capture(mobile, "mobile-menu", "Mobile conversation navigation with the discovered child session.")
        self.closeoverlay(mobile)
        self.opencomponents(mobile)
        self.touchgeometry(mobile, ("#close-components", '[data-component="spawn"] [role="switch"]'))
        self.capture(mobile, "mobile-components", "Live component catalogue at a 390-pixel mobile viewport.")
        self.closeoverlay(mobile)
        self.check("Responsive layout and touch targets", "Every captured desktop and mobile state stayed within the viewport without document/body overflow; measured primary mobile targets met the chosen 44 CSS pixel design criterion.")

        previous = self.state(desktop)["active"]
        desktop.locator("#new-session").click()
        expect(desktop.get_by_text("The child review completed independently.", exact=False)).not_to_be_visible()
        current = self.state(desktop)
        assert current["active"] != previous
        assert any(session["id"] == previous and session["events"] for session in current["sessions"])
        self.check("New session preserves history", "A new host session became active while the existing child's committed events remained available.")

        self.send(desktop, '<img src=x onerror="window.webEvidenceXss=true">')
        expect(desktop.get_by_text(REPLY, exact=False)).to_be_visible()
        assert desktop.evaluate("window.webEvidenceXss === undefined")
        assert desktop.locator('img[src="x"]').count() == 0
        self.check("Conversation content remains text", "HTML-looking user input remained text and did not execute an image error handler.")

        failedviews = []

        def interruptview(route):
            waiting = "wait=true" in route.request.url
            if not waiting and not failedviews:
                failedviews.append(route.request.url)
                route.fulfill(status=200, content_type="application/json", body="interrupted view response")
            else:
                route.continue_()

        desktop.route("**/view/**", interruptview)
        acknowledged = "Keep this acknowledged prompt only once."
        self.send(desktop, acknowledged)
        expect(composer).to_have_value("")
        expect(desktop.get_by_text(acknowledged, exact=True)).to_be_visible()
        expect(desktop.locator("#connection-label")).to_have_text("Connected")
        desktop.unroute("**/view/**", interruptview)
        assert len(failedviews) == 1
        history = next(session["events"] for session in self.state(desktop)["sessions"] if session["id"] == current["active"])
        assert sum(event.get("type") == "UserMessage" and event.get("content") == acknowledged for event in history) == 1
        self.check("Accepted submission survives view failure", "An intentionally malformed follow-up view response did not turn an acknowledged submission into a retry: the composer cleared, the view recovered, and the prompt appeared once in committed history.")

        assert not self.pageerrors, f"Browser exceptions: {self.pageerrors}"
        assert not self.consoleerrors, f"Browser console errors: {self.consoleerrors}"
        assert all(response["status"] < 400 for response in self.responses), "An application request failed"
        self.check("Browser and HTTP health", "No page exceptions, console errors, or failed same-origin HTTP responses were observed during the interaction scenarios.")


def provenance():
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPOSITORY, text=True).strip()
    expected = os.environ.get("GITHUB_SHA", commit)
    assert commit == expected, f"Checked-out source {commit} does not match GITHUB_SHA {expected}"
    changed = subprocess.check_output(["git", "status", "--porcelain"], cwd=REPOSITORY, text=True).splitlines()
    sources = sorted((REPOSITORY / "src/plugins/web").glob("*"))
    sources += [REPOSITORY / path for path in ("Project.toml", "src/plugins/web.jl", "src/plugins/webviews.jl", "src/plugins/catalogue.jl", "src/plugins/host.jl", "src/plugins/observers.jl", "src/plugins/registry.jl", "examples/webevidence.jl")]
    sources.append(pathlib.Path(__file__).resolve())
    return {"commit": commit, "working_tree_dirty": bool(changed), "changed_paths": changed, "files": {str(path.relative_to(REPOSITORY)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources if path.is_file()}}


def report(results, output):
    escape = html.escape
    source = results["source"]["commit"]
    repository = os.environ.get("GITHUB_REPOSITORY", "D3MZ/julia-forever-5")
    checks = "".join(f'<tr><td>{"PASS" if check["passed"] else "FAIL"}</td><td><strong>{escape(check["name"])}</strong><p>{escape(check["detail"])}</p></td></tr>' for check in results["checks"])
    images = "".join(f'<section><h2>{escape(capture["description"])}</h2><p>{capture["viewport"]["width"]} × {capture["viewport"]["height"]} · Chromium {escape(capture["browser"])} · <a href="{escape(capture["file"].replace(".png", ".json"))}">Recorded state and provenance</a></p><a href="{escape(capture["file"])}"><img src="{escape(capture["file"])}" alt="{escape(capture["description"])}"></a></section>' for capture in results["screenshots"])
    document = f'''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Julia Forever web execution evidence</title><style>*{{box-sizing:border-box}}body{{margin:0;background:#0b0b14;color:#e7e3f4;font:15px/1.55 system-ui,sans-serif}}main{{max-width:1200px;margin:auto;padding:32px}}h1{{font-size:28px}}h2{{font-size:18px}}a{{color:#53e2e8}}p{{color:#b5adc9}}section{{margin:28px 0;padding-top:20px;border-top:1px solid #403956}}img{{display:block;max-width:100%;height:auto;margin-top:16px}}table{{border-collapse:collapse;width:100%}}td{{padding:12px;vertical-align:top;border-bottom:1px solid #403956}}td:first-child{{font-family:monospace;color:#b4ed8b}}td p{{margin:4px 0}}code{{overflow-wrap:anywhere}}</style><main><h1>Web execution evidence</h1><p>Actual Julia host and browser, deterministic provider, no paid model credentials. Screenshots document observed states; assertions check functionality and layout. No cross-platform pixel-baseline comparison is claimed.</p><p><a href="https://github.com/{escape(repository)}/commit/{escape(source)}">Source <code>{escape(source)}</code></a> · Working tree dirty: {str(results["source"]["working_tree_dirty"]).lower()} · <a href="results.json">Machine-readable results</a> · <a href="server.log">Julia server log</a></p><table>{checks}</table>{images}</main></html>'''
    (output / "index.html").write_text(document)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", default="evidence/web")
    parser.add_argument("--julia", default="julia")
    parser.add_argument("--url", help="Use an already-running examples/webevidence.jl server.")
    parser.add_argument("--control-url", help="Control server returned in the fixture ready JSON, required with --url.")
    parser.add_argument("--startup-timeout", type=float, default=180)
    arguments = parser.parse_args()
    expect.set_options(timeout=15000)
    output = pathlib.Path(arguments.output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    results = {"schema": 1, "source": provenance(), "environment": {"python": platform.python_version(), "platform": platform.platform(), "playwright": importlib.metadata.version("playwright")}, "checks": [], "screenshots": [], "measurements": []}
    evidence = None
    failure = None
    try:
        with fixture(arguments, output) as server, sync_playwright() as playwright:
            executable = os.environ.get("PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH")
            browser = playwright.chromium.launch(**({"executable_path": executable} if executable else {}))
            evidence = Evidence(browser, server, output)
            results["fixture"] = server
            try:
                evidence.run()
            except Exception:
                for index, context in enumerate(browser.contexts):
                    for pageindex, page in enumerate(context.pages):
                        page.screenshot(path=str(output / f"failure-{index}-{pageindex}.png"), full_page=True)
                raise
            finally:
                browser.close()
    except Exception as error:
        failure = error
        results["failure"] = str(error)
    finally:
        if evidence:
            results.update({"checks": evidence.checks, "screenshots": evidence.screenshots, "measurements": evidence.measurements, "console_errors": evidence.consoleerrors, "page_errors": evidence.pageerrors, "http_responses": evidence.responses})
        if failure:
            results["checks"].append({"name": "Browser execution", "passed": False, "detail": str(failure)})
        (output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        report(results, output)
    if failure:
        raise failure
    for previousfailure in output.glob("failure-*-*.png"):
        previousfailure.unlink()
    print(f'Passed {len(results["checks"])} browser checks; captured {len(results["screenshots"])} real web states for {results["source"]["commit"]}.')


if __name__ == "__main__":
    main()
