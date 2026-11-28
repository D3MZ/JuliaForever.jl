# Web component

The web interface is the existing `web` slot. Its HTTP adapter lives in `src/plugins/web.jl`, Julia presentation in `src/plugins/webviews.jl`, and browser bridge and CSS in `src/plugins/web/`. It does not own the agent loop, credentials, model protocols, component registry, or terminal presentation.

## Launch and composition

```julia
using JuliaForever5

host = Host(AgentSpec())
server = serveweb(host; port=8080)
```

`serveweb(host)` composes the host with its `web` implementation. The lower-level adapter retains the existing callable contract and accepts host-owned snapshot, catalogue, and control callbacks. A standalone adapter can still be launched with `serveweb(text -> submit(host, text); events=host.events)`; the host composition is what adds the live catalogue and independent subscription.

The production web assets have no JavaScript package dependencies, build step, external fonts, or external requests. The Julia server serves the HTML, CSS, and module directly.

## Julia presentation

`webpage()` renders the application shell and SVG icons in Julia. `webviews(snapshot; sessionquery, componentquery, componentfilter, commandquery)` renders named HTML fragments from the selected host snapshot. Julia owns session titles, transcript and Markdown rendering, component discovery and filtering, command search, usage, and run status. The response includes only the selected session and model metadata needed by native browser controls, plus the HTML patches.

[HypertextLiteral](https://juliapluto.github.io/HypertextLiteral.jl/stable/) provides contextual HTML and attribute escaping. The [Julia Markdown parser](https://docs.julialang.org/en/v1/stdlib/Markdown/) supplies the syntax tree; explicit Julia methods render its blocks and inline nodes through HypertextLiteral. User and model HTML stays text. Links accept HTTP and HTTPS; other schemes receive no navigable `href`. Markdown image references become labelled links. Code blocks retain their original text for copying.

The renderer loads at the web boundary. Loading the harness or launching a replacement `web` component does not load HypertextLiteral or its dependency Tricks. The existing HTTP adapter, host subscriptions, and session journals remain the source of state; no additional reactive runtime or frontend state store is introduced.

The small browser module sends actions and query values, applies trusted server-rendered fragments, and handles browser-specific behavior: drafts, focus, native dialogs, clipboard access, responsive navigation, scroll following, and per-tab session selection. It does not parse Markdown, maintain conversation histories, discover components, or reduce agent events. Identical patches are skipped. Committed messages and streamed partial text use separate fragments, preserving the committed transcript DOM while tokens arrive.

## Component catalogue

`ComponentController` resolves registered root-scope `Service{:role}` components. Display metadata is optional; unknown roles receive a generated label and the Extensions category. The browser never contains a duplicate component catalogue.

```julia
controller = ComponentController(host;
    metadata=(inspector=(name="Inspection", description="Inspect the current workspace.", category="Tools"),))
server = serveweb(host; controller)

using Components
register!(controller.runtime, components((; inspector=Returns("Inspection available")))...)
```

Opening Components discovers the new role. Completed runs refresh discovery, so a registration performed through agent work also appears without a frontend build. A callback replacement is reconciled with the installed host profile by callback identity. Host-originated profile changes remain intact; reading the catalogue must not overwrite a newer installation with a stale registry snapshot.

| Operation | Semantics |
|---|---|
| Disable an optional role | Replace only its callback with the role's explicit disabled behavior. |
| Re-enable | Restore the saved callback. |
| Disable a tool capability | Its declared tools leave subsequent provider requests; the disabled callback cannot perform the original operation. |
| Replace a component externally | Discover its new callback and preserve unrelated profile values. |
| Read required contracts | Display their state and the reason they cannot be removed by a generic toggle. |
| Toggle while a run is executing | The existing run keeps its captured profile; later submissions use the installed profile. |
| Reload the browser | Retrieve controller state from Julia. |
| Restart Julia | Recreate the controller; persistent profiles remain a separate configuration concern. |

Core role metadata describes presentation and valid disable behavior. It does not determine discovery: the actual registered roles determine the catalogue. A custom capability can declare `tools=(...)` in its metadata to keep its advertised tool names aligned with its toggle. Current interface instances continue running when an interface capability is disabled for future launches.

## Independence and the design matrix

The README's measured matrix is defined over registered callback identities. Replacing `web` changes the `web` callback and preserves the other nineteen base callbacks. Component toggles use that same replacement operation. Tool advertisement and later run results remain dataflow through the fixed kernel; a diagonal replacement matrix does not imply that disabling filesystem access leaves a file-using task's result unchanged.

Two existing boundaries needed repair:

1. Web and terminal implementations shared `interfaces.jl`. The web tail was extracted mechanically; subsequent browser work touches web-owned files.
2. A Channel has one consumer. Attaching two adapters to `host.events` divided notices. `subscribe(host)` gives each adapter its own channel. Publishing duplicates notices to each subscription and the legacy channel, without waiting on a UI reader. Detachment closes only that subscription.

The legacy Host also has a global active session. Browser requests therefore carry a session target. Scoped host submission captures that target while scheduling and restores the global selection; a terminal switch cannot send browser text to the wrong session. Each browser tab retains its own selection.

New tests go beyond callback identity: two observers receive the same complete parent/child sequence, closing one observer does not interrupt another, toggles preserve unrelated callbacks, and late definitions cross a native Julia world-age boundary. No terminal implementation or rendering code is changed by the web component.

## HTTP contract

| Method and path | Result |
|---|---|
| `GET /` | Julia-rendered browser application shell. |
| `GET /view` | Current Julia HTML fragments, selected-session metadata, and event cursor. |
| `GET /view/<cursor>?wait=true` | Wait for notices or a bounded heartbeat, then render an authoritative snapshot. |
| `GET /state` | Sessions, histories, streamed partial text, model, usage, components, generation, and event cursor. |
| `GET /components` | Current live catalogue and generation. |
| `POST /components/<id>` | Apply JSON `{"enabled": false}` or `{"enabled": true}` and return confirmed state. |
| `POST /runs` | Submit plain text or a slash command; return immediately with the run/session identity. |
| `GET /runs/<id>` | Recorded notices and completion for one run. |
| `GET /events/<cursor>` | Recorded notices after the supplied cursor. |
| `GET /events/<cursor>?wait=true` | Wait on a native condition for new notices or a bounded heartbeat. |

`X-JuliaForever-Session` selects the browser's session for view, state, and submission requests. The view query parameters `sessions`, `components`, `filter`, and `commands` control search and catalogue filtering in Julia. Existing text-only callers and event APIs remain supported. Invalid boundary input produces an HTTP error without creating or selecting a nonexistent session. The default server binds loopback.

The server captures the event cursor with its streamed snapshot. The browser rejects outdated responses after a query or selection changes and does not apply views older than its current cursor. The server's feed is in-process observation history; it is separate from committed session journals.

Refreshes replay status notices from the last applied cursor, so command output survives a simultaneous view update. A successful submission acknowledgement remains accepted if its follow-up view request fails; the browser clears that submitted draft and retries the view. Finished notices determine completion before the emitting task returns, while queued work retains its own running state.

## Visual design

The palette matches the concurrently developed terminal theme: background `#0b0b14`, surface `#191627`, pink `#ff5fd2`, cyan `#53e2e8`, and violet `#b48cff`. Pink marks selection and sending, cyan marks live activity, and violet marks component controls. Conversation text uses system fonts; code, roles, and compact status use monospace.

The layout has a collapsible session rail, a single transcript, and an anchored composer. Tool details are collapsed. Components opens as a searchable drawer with ordinary switches and confirmed backend state. The narrow layout uses a session drawer and preserves the composer. Native dialogs handle focus containment and Escape; reduced-motion preferences remove animation.

Primary-source references:

| Reference | Applied idea |
|---|---|
| [Gum choose options](https://github.com/charmbracelet/gum/blob/main/choose/options.go) | Pink selected/cursor state and violet hierarchy; the exact project palette above follows the sibling terminal implementation. |
| [assistant-ui architecture](https://www.assistant-ui.com/docs/architecture) | Presentation dispatches actions to the owning runtime/backend. |
| [assistant-ui primitives](https://github.com/assistant-ui/assistant-ui/blob/main/apps/docs/content/docs/primitives/index.mdx) | Separate ordinary keyboard, focus, and streaming behavior from appearance. |
| [Open WebUI tools](https://docs.openwebui.com/features/extensibility/plugin/tools/) | Discoverable tool rows with real enable/disable semantics. |
| [HypertextLiteral](https://juliapluto.github.io/HypertextLiteral.jl/stable/) | Julia HTML composition with contextual escaping and no frontend build. |
| [Julia Markdown](https://docs.julialang.org/en/v1/stdlib/Markdown/) | Parse conversation formatting once in Julia and render its syntax tree explicitly. |
| [Playwright screenshot assertions](https://playwright.dev/docs/test-snapshots) | Screenshot baselines depend on browser/platform/font environment; capture alone is not a pixel regression comparison. |

These are references for interaction and architecture. Their implementations are not copied into the application.

## CI evidence

```sh
julia --project --threads=4,1 -e 'using Pkg; Pkg.test()'
python scripts/web_evidence.py --output evidence/web
```

The browser script starts `examples/webevidence.jl`, which uses the actual Host, registry, HTTP adapter, threads, tools, and event stream. Only the provider's responses are deterministic fixtures. Provider and child runs wait on explicit channels so responsive behavior is asserted without guessing a completion delay. Dynamic registration happens through an executed tool request and a registry-owning task.

CI uploads screenshots, browser assertions, server logs, backend-state JSON, source hashes, browser version, and viewport sizes. Main-branch CI publishes the verified files to the existing evidence branch and links them in the workflow summary. No paid model credentials are used. Screenshots document the executed states; functional and viewport assertions are regression gates. Timing samples include their measurement method and are not presented as application latency benchmarks.
