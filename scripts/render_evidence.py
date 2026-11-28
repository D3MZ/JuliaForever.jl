"""Render observed Julia integration results; capture the rendered page with Chromium."""

import html
import os
import pathlib
import sys
import tomllib

from playwright.sync_api import sync_playwright


path = pathlib.Path(sys.argv[1]).resolve()
results = tomllib.loads(path.read_text())
checks, trace = results["checks"], results["trace"]
assert results["schema"] == 1
assert checks and all(check["passed"] is True for check in checks), "A composition scenario failed or was not recorded"
assert trace, "Execution trace is missing"
assert results["source"] == os.environ.get("GITHUB_SHA", results["source"]), "Evidence belongs to another commit"

escape = html.escape
repository = os.environ.get("GITHUB_REPOSITORY", "D3MZ/julia-forever-5")
run = os.environ.get("GITHUB_RUN_ID", "local")
attempt = os.environ.get("GITHUB_RUN_ATTEMPT", "1")
source = results["source"]
runurl = f"https://github.com/{repository}/actions/runs/{run}"
sourceurl = f"https://github.com/{repository}/commit/{source}"

checkrows = "".join(f'<tr><td class="pass">PASS</td><td><strong>{escape(check["name"])}</strong><p>{escape(check["detail"])}</p></td></tr>' for check in checks)
tracerows = "".join(f'<tr><td>{index}</td><td>{escape(str(event["session"]))}</td><td><code>{escape(event["event"])}</code></td><td>{escape(event["content"])}</td></tr>' for index, event in enumerate(trace, 1))
componentrows = "".join(f'<tr><td><code>{escape(component["name"])}</code></td><td>{escape(component["provides"])}</td><td>{escape(component["requires"])}</td></tr>' for component in results.get("components", ()))
components = f'<section><h2>Registered components</h2><table><thead><tr><th>Name</th><th>Provides</th><th>Requires</th></tr></thead><tbody>{componentrows}</tbody></table></section>' if componentrows else ""

document = f'''<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>JuliaForever5 · Execution evidence</title>
<style>
*{{box-sizing:border-box}}body{{margin:0;background:#f5f5f7;color:#202124;font:15px/1.5 system-ui,sans-serif}}main{{max-width:1280px;margin:auto;padding:40px}}h1{{font-size:28px;margin:0 0 8px;letter-spacing:-.6px}}h2{{font-size:17px;margin:0 0 16px}}p{{margin:4px 0 0;color:#5c626b}}a{{color:#1558a6;text-decoration:none}}header{{margin-bottom:28px}}.meta{{display:flex;gap:24px;flex-wrap:wrap;font-size:13px;margin-top:16px}}section{{background:white;border:1px solid #dfe2e5;border-radius:12px;padding:24px;margin:20px 0}}table{{width:100%;border-collapse:collapse;text-align:left}}th{{font-size:12px;font-weight:500;color:#68707b;padding:0 14px 10px 0;border-bottom:1px solid #e5e7eb}}td{{padding:12px 14px 12px 0;vertical-align:top;border-bottom:1px solid #edf0f2}}tr:last-child td{{border-bottom:0}}td p{{font-size:13px}}.pass{{color:#216e3a;font:600 12px/1.8 ui-monospace,monospace;width:68px}}code{{font:13px/1.6 ui-monospace,monospace}}.trace td{{font-size:13px}}.trace td:last-child{{overflow-wrap:anywhere}}footer{{font-size:12px;color:#68707b;margin-top:22px}}.count{{color:#216e3a;font-weight:600}}.label{{font-size:12px;color:#68707b;margin-bottom:8px;letter-spacing:.3px}}
</style>
<main>
<header><div class="label">JULIAFOREVER5</div><h1>Plugin composition · execution evidence</h1><p>Deterministic provider fixture, actual plugin execution, recorded assertions and events.</p><div class="meta"><span>Julia {escape(results["julia"])}</span><a href="{escape(sourceurl)}">Commit <code>{escape(source[:12])}</code></a><a href="{escape(runurl)}">CI run {escape(run)} · attempt {escape(attempt)}</a><span class="count">{len(checks)} / {len(checks)} scenarios passed</span></div></header>
<section><h2>Composition checks</h2><table><tbody>{checkrows}</tbody></table></section>
<section id="eventtrace"><h2>Recorded event trace · <code>{escape(source[:12])}</code></h2><table class="trace"><thead><tr><th>#</th><th>Session</th><th>Event</th><th>Content</th></tr></thead><tbody>{tracerows}</tbody></table></section>
{components}
<footer>Generated from <a href="results.toml">results.toml</a> after the Julia test command succeeded. <a href="tests.txt">Test log</a> · <a href="demo.txt">Demo log</a>. These scenarios verify the documented contracts; arbitrary plugin callbacks remain the author's responsibility.</footer>
</main></html>'''

output = path.parent
pagefile = output / "index.html"
pagefile.write_text(document)
with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    page = browser.new_page(viewport={"width": 1440, "height": 1000}, device_scale_factor=1)
    page.goto(pagefile.as_uri())
    assert page.locator(".pass").count() == len(checks)
    assert page.locator(".trace tbody tr").count() == len(trace)
    page.screenshot(path=str(output / "composition.png"), full_page=True)
    page.locator("#eventtrace").screenshot(path=str(output / "event-trace.png"))
    browser.close()

print(f"Rendered {len(checks)} observed scenarios and {len(trace)} events to {output / 'composition.png'}")
