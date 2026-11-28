"""Render replacement identity, behavioral contracts and Julia execution evidence."""

import html
import os
import pathlib
import sys
import textwrap
import tomllib

from playwright.sync_api import sync_playwright


def replacement_svg(matrix, source, sourceurl):
    labels, rows = matrix["labels"], matrix["rows"]
    assert labels and len(rows) == len(labels)
    assert all(len(row) == len(labels) for row in rows)
    assert all(value in (False, True, 0, 1) for row in rows for value in row)
    cell, left, top = 29, 190, 220
    width, height = left + cell * len(labels) + 36, top + cell * len(labels) + 112
    columns = "".join(f'<text transform="translate({left + (index + .5) * cell},{top - 12}) rotate(-55)" text-anchor="start">{html.escape(label)}</text>' for index, label in enumerate(labels))
    rowlabels = "".join(f'<text x="{left - 14}" y="{top + (index + .5) * cell + 4}" text-anchor="end">{html.escape(label)}</text>' for index, label in enumerate(labels))
    cells = "".join(f'<g><rect x="{left + column * cell}" y="{top + row * cell}" width="{cell}" height="{cell}" fill="{("#236342" if row == column else "#a33836") if value else "#f1f3f5"}" stroke="#ffffff"/><text x="{left + (column + .5) * cell}" y="{top + (row + .5) * cell + 4}" text-anchor="middle" fill="{"#ffffff" if value else "#7a8088"}">{int(value)}</text></g>' for row, values in enumerate(rows) for column, value in enumerate(values))
    offdiagonal = sum(bool(value) for row, values in enumerate(rows) for column, value in enumerate(values) if row != column)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img" aria-labelledby="title description">
<title id="title">Measured component replacement influence</title><desc id="description">Rows are observed plugin slots; columns are replaced components. Each cell is recorded from Julia component replacement. Source commit {html.escape(source)}.</desc>
<rect width="100%" height="100%" fill="#ffffff"/><style>text{{font:12px ui-monospace,monospace}}.heading{{font:600 24px system-ui,sans-serif}}.note{{font:13px system-ui,sans-serif;fill:#565d67}}</style>
<text x="28" y="38" class="heading">Measured replacement influence</text>
<text x="28" y="65" class="note">1: registered implementation changed. 0: implementation stayed identical.</text>
<text x="{left}" y="98" class="note">Columns: replaced components</text>
<text x="28" y="{top - 16}" class="note">Rows: observed slots</text>
{columns}{rowlabels}{cells}
<text x="28" y="{height - 77}" class="note">{len(labels)} replacements · {sum(bool(value) for row in rows for value in row)} changed slots · {offdiagonal} off-diagonal changes</text>
<text x="28" y="{height - 51}" class="note">Implementation identity measurement. Runtime event flow is recorded separately.</text>
<a href="{html.escape(sourceurl)}"><text x="28" y="{height - 24}" class="note">Source {html.escape(source)}</text></a>
</svg>'''


CONTRACT_STATES = {
    "pass": ("P", "#236342", "Passed probe"),
    "fail": ("F", "#b42318", "Reproduced gap"),
    "boundary": ("L", "#996515", "Documented limit"),
    "untested": ("?", "#667085", "Not verified"),
}


def contract_svg(contracts, labels, source, sourceurl):
    cell, left, top, rowheight = 29, 340, 235, 40
    width, height = left + cell * len(labels) + 42, top + rowheight * len(contracts) + 116
    columns = "".join(f'<text transform="translate({left + (index + .5) * cell},{top - 12}) rotate(-55)" text-anchor="start">{html.escape(label)}</text>' for index, label in enumerate(labels))
    rows = []
    for row, contract in enumerate(contracts):
        symbol, color, state = CONTRACT_STATES[contract["status"]]
        position = top + (row + .5) * rowheight + 4
        lines = textwrap.wrap(contract["name"], width=44)
        rowlabel = "".join(f'<tspan x="{left - 14}" y="{position + (index - (len(lines) - 1) / 2) * 13}">{html.escape(line)}</tspan>' for index, line in enumerate(lines))
        rows.append(f'<text text-anchor="end">{rowlabel}</text>')
        for column, label in enumerate(labels):
            measured = label in contract["roles"]
            fill, text = (color, symbol) if measured else ("#eef1f5", "·")
            description = f'{state}: {contract["detail"]}' if measured else "This role has no contract assertion in this row."
            rows.append(f'<g><title>{html.escape(description)}</title><rect x="{left + column * cell}" y="{top + row * rowheight}" width="{cell}" height="{rowheight}" fill="{fill}" stroke="#ffffff"/><text x="{left + (column + .5) * cell}" y="{position}" text-anchor="middle" fill="{"#ffffff" if measured else "#98a2b3"}">{text}</text></g>')
    legend = "".join(f'<rect x="{28 + index * 235}" y="88" width="19" height="19" rx="3" fill="{color}"/><text x="{55 + index * 235}" y="102" class="note">{symbol}: {label}</text>' for index, (symbol, color, label) in enumerate(CONTRACT_STATES.values()))
    counts = " · ".join(f'{label}: {sum(contract["status"] == status for contract in contracts)}' for status, label in (("pass", "Passed probes"), ("fail", "Reproduced gaps"), ("boundary", "Documented limits"), ("untested", "Unverified")))
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img" aria-labelledby="title description">
<title id="title">Behavioral contract audit</title><desc id="description">Rows are executed contract probes, reviewed limits, or unverified claims. Columns identify roles assessed by each row, not individual causes. Dots have no contract assertion. Source {html.escape(source)}.</desc>
<rect width="100%" height="100%" fill="#ffffff"/><style>text{{font:11px ui-monospace,monospace}}.heading{{font:600 24px system-ui,sans-serif}}.note{{font:12px system-ui,sans-serif;fill:#565d67}}</style>
<text x="28" y="38" class="heading">Behavioral contract audit</text>
<text x="28" y="64" class="note">Rows: observed contracts and limits. Columns: participating roles. A failure belongs to the row.</text>
{legend}
<text x="28" y="131" class="note">· = not assessed by this probe. A passing probe covers only its stated scenario.</text>
{columns}{''.join(rows)}
<text x="28" y="{height - 78}" class="note">{html.escape(counts)}</text>
<text x="28" y="{height - 51}" class="note">No diagonal target. Intended dataflow is compatible with passing contracts; unknowns remain visible.</text>
<a href="{html.escape(sourceurl)}"><text x="28" y="{height - 24}" class="note">Source {html.escape(source)}</text></a>
</svg>'''


path = pathlib.Path(sys.argv[1]).resolve()
results = tomllib.loads(path.read_text())
checks, trace = results["checks"], results["trace"]
contracts = results["contracts"]
assert results["schema"] == 2
assert checks and all(check["passed"] is True for check in checks), "A composition scenario failed or was not recorded"
assert contracts and all(contract["status"] in CONTRACT_STATES for contract in contracts), "Behavioral audit is missing or invalid"
assert all(contract["status"] == contract["expected"] for contract in contracts), "A contract regressed or a known gap changed; update its audited expectation"
assert len({contract["id"] for contract in contracts}) == len(contracts), "Duplicate contract evidence"
assert trace, "Execution trace is missing"
assert results["source"] == os.environ.get("GITHUB_SHA", results["source"]), "Evidence belongs to another commit"

escape = html.escape
repository = os.environ.get("GITHUB_REPOSITORY", "D3MZ/julia-forever-5")
run = os.environ.get("GITHUB_RUN_ID", "local")
attempt = os.environ.get("GITHUB_RUN_ATTEMPT", "1")
source = results["source"]
runurl = f"https://github.com/{repository}/actions/runs/{run}"
sourceurl = f"https://github.com/{repository}/commit/{source}"
output = path.parent
assert (output / "terminal.svg").is_file(), "Julia's native Tachikoma render is missing"
assert (output / "swarm.svg").is_file(), "Julia's native swarm session render is missing"
(output / "axiomatic.svg").write_text(replacement_svg(results["matrix"], source, sourceurl))
contractlabels = ["Components", "kernel", *(component["name"] for component in results["components"])]
assert all(set(contract["roles"]) <= set(contractlabels) for contract in contracts), "Unknown role in contract audit"
(output / "contracts.svg").write_text(contract_svg(contracts, contractlabels, source, sourceurl))
contractreport = ["# Behavioral contract audit", "", f"[Source commit]({sourceurl}) · [CI run]({runurl})", "", "Statuses distinguish executed passes, reproduced gaps, documented limits, and unverified claims. Roles identify participants, not causal blame. Passing CI does not erase known gaps or limits.", "", "| Status | Contract | Evidence | Participants |", "|---|---|---|---|"]
for contract in contracts:
    evidenceurl = f'https://github.com/{repository}/blob/{source}/{contract["source"]}'
    detail = contract["detail"].replace("|", "\\|").replace("\n", " ")
    contractreport.append(f'| {CONTRACT_STATES[contract["status"]][2]} | {contract["name"]} | {detail} [{contract["method"]}]({evidenceurl}) | {", ".join(contract["roles"])} |')
(output / "contracts.md").write_text("\n".join(contractreport) + "\n")

checkrows = "".join(f'<tr><td class="pass">PASS</td><td><strong>{escape(check["name"])}</strong><p>{escape(check["detail"])}</p></td></tr>' for check in checks)
contractrows = "".join(f'<tr><td style="color:{CONTRACT_STATES[contract["status"]][1]}"><strong>{escape(CONTRACT_STATES[contract["status"]][2])}</strong></td><td><strong>{escape(contract["name"])}</strong><p>{escape(contract["detail"])}</p><p>{escape(contract["method"])} · <a href="https://github.com/{escape(repository)}/blob/{escape(source)}/{escape(contract["source"])}">Evidence source</a></p></td><td>{escape(", ".join(contract["roles"]))}</td></tr>' for contract in contracts)
tracerows = "".join(f'<tr><td>{index}</td><td>{escape(str(event["session"]))}</td><td><code>{escape(event["event"])}</code></td><td>{escape(event["content"])}</td></tr>' for index, event in enumerate(trace, 1))
componentrows = "".join(f'<tr><td><code>{escape(component["name"])}</code></td><td>{escape(component["provides"])}</td><td>{escape(component["requires"])}</td></tr>' for component in results.get("components", ()))
components = f'<section><h2>Registered components</h2><table><thead><tr><th>Name</th><th>Provides</th><th>Requires</th></tr></thead><tbody>{componentrows}</tbody></table></section>' if componentrows else ""
provenance = f'<p class="provenance">Source <a href="{escape(sourceurl)}"><code>{escape(source)}</code></a> · Julia {escape(results["julia"])}</p>'

document = f'''<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Julia Forever · Execution evidence</title>
<style>
*{{box-sizing:border-box}}body{{margin:0;background:#f5f5f7;color:#202124;font:15px/1.5 system-ui,sans-serif}}main{{max-width:1280px;margin:auto;padding:40px}}h1{{font-size:28px;margin:0 0 8px;letter-spacing:-.6px}}h2{{font-size:17px;margin:0 0 16px}}p{{margin:4px 0 0;color:#5c626b}}a{{color:#1558a6;text-decoration:none}}header{{margin-bottom:28px}}.meta{{display:flex;gap:24px;flex-wrap:wrap;font-size:13px;margin-top:16px}}section{{background:white;border:1px solid #dfe2e5;border-radius:12px;padding:24px;margin:20px 0}}table{{width:100%;border-collapse:collapse;text-align:left}}th{{font-size:12px;font-weight:500;color:#68707b;padding:0 14px 10px 0;border-bottom:1px solid #e5e7eb}}td{{padding:12px 14px 12px 0;vertical-align:top;border-bottom:1px solid #edf0f2}}tr:last-child td{{border-bottom:0}}td p{{font-size:13px}}.pass{{color:#216e3a;font:600 12px/1.8 ui-monospace,monospace;width:68px}}code{{font:13px/1.6 ui-monospace,monospace}}.trace td{{font-size:13px}}.trace td:last-child{{overflow-wrap:anywhere}}footer{{font-size:12px;color:#68707b;margin-top:22px}}.count{{color:#216e3a;font-weight:600}}.label{{font-size:12px;color:#68707b;margin-bottom:8px;letter-spacing:.3px}}.provenance{{font-size:12px;margin-top:16px}}img{{display:block;max-width:100%;height:auto}}#terminal img{{width:100%}}#replacement img{{margin:12px auto}}
</style>
<main>
<header><div class="label">JULIA FOREVER</div><h1>Execution evidence</h1><p>Deterministic provider fixture, actual plugin execution, recorded assertions and events.</p><div class="meta"><span>Julia {escape(results["julia"])}</span><a href="{escape(sourceurl)}">Commit <code>{escape(source[:12])}</code></a><a href="{escape(runurl)}">CI run {escape(run)} · attempt {escape(attempt)}</a><span class="count">{len(checks)} / {len(checks)} scenarios passed</span></div></header>
<section id="replacement"><h2>Measured component replacement influence</h2><p>Rows observe registered implementation identity after each replacement. The shared kernel's runtime dataflow is a separate relationship.</p><img src="axiomatic.svg" alt="Measured replacement matrix from Julia component registrations">{provenance}</section>
<section id="contracts"><h2>Behavioral contract audit</h2><p>Green records a passed probe; red records a reproduced gap; amber records a documented boundary; gray records an unverified claim. Participating roles are not a causal blame assignment. Empty intersections are not isolation evidence.</p><img src="contracts.svg" alt="Behavioral contract matrix with observed gaps, limits and unverified cases">{provenance}</section>
<section id="contractdetails"><h2>Contract evidence and remaining gaps</h2><p>CI requires promised contracts to pass and known gaps to retain their explicit classification. Fixing a known gap requires updating its expectation; a passing workflow does not turn red or amber cells green.</p><table><thead><tr><th>Observed status</th><th>Probe or boundary</th><th>Participating roles</th></tr></thead><tbody>{contractrows}</tbody></table></section>
<section id="terminal"><h2>Actual Tachikoma terminal output</h2><img src="terminal.svg" alt="Native Tachikoma widget rendering of the executed tool scenario"><p>Rendered by Julia from the completed scenario's session. The provider response is a deterministic fixture.</p>{provenance}</section>
<section id="swarm"><h2>Executed parent and child sessions</h2><img src="swarm.svg" alt="Native Tachikoma rendering of the actual parent and child sessions"><p>Each tab represents a session produced by the execution scenarios. The selected parent explicitly starts, inspects, and retrieves its child's result.</p>{provenance}</section>
<section><h2>Composition checks</h2><table><tbody>{checkrows}</tbody></table></section>
<section id="eventtrace"><h2>Recorded event trace</h2><table class="trace"><thead><tr><th>#</th><th>Session</th><th>Event</th><th>Content</th></tr></thead><tbody>{tracerows}</tbody></table>{provenance}</section>
{components}
<footer>Generated from <a href="results.toml">results.toml</a> and the native <a href="terminal.svg">Tachikoma render</a> after the Julia test command succeeded. <a href="tests.txt">Test log</a> · <a href="demo.txt">Execution log</a>.</footer>
</main></html>'''

pagefile = output / "index.html"
pagefile.write_text(document)
with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    page = browser.new_page(viewport={"width": 1440, "height": 1000}, device_scale_factor=1)
    page.goto(pagefile.as_uri())
    page.locator("#terminal img").evaluate("image => image.decode()")
    page.locator("#swarm img").evaluate("image => image.decode()")
    page.locator("#replacement img").evaluate("image => image.decode()")
    page.locator("#contracts img").evaluate("image => image.decode()")
    assert page.locator(".pass").count() == len(checks)
    assert page.locator(".trace tbody tr").count() == len(trace)
    page.screenshot(path=str(output / "composition.png"), full_page=True)
    page.locator("#eventtrace").screenshot(path=str(output / "event-trace.png"))
    page.locator("#terminal").screenshot(path=str(output / "terminal.png"))
    page.locator("#swarm").screenshot(path=str(output / "swarm.png"))
    page.locator("#contracts").screenshot(path=str(output / "contracts.png"))
    browser.close()

print(f"Rendered {len(checks)} observed scenarios, {len(contracts)} behavioral contracts, {len(trace)} events, replacement matrix and native Tachikoma output for {source}")
