using HypertextLiteral: @htl
import Markdown

const WEBICONS = (
    plus="M9 3v12M3 9h12", close="m4 4 10 10M14 4 4 14", search="M13 8a5 5 0 1 1-10 0 5 5 0 0 1 10 0Zm-1 4 4 4",
    theme="M9 2a7 7 0 1 0 0 14 7 7 0 1 0 0-14Zm0 0v14m0-4 4-4m-4 1 3-3m-3 9 5-5",
    components="M2.5 2.5h5v5h-5zM10.5 2.5h5v5h-5zM2.5 10.5h5v5h-5zM10.5 10.5h5v5h-5z", sidebar="M2 3h14v12H2zM7 3v12",
    command="M6 6V4a2 2 0 1 0-2 2h8a2 2 0 1 0-2-2v8a2 2 0 1 0 2-2H4a2 2 0 1 0 2 2V6", chevron="m5 7 4 4 4-4",
    up="M9 14V4m-5 5 5-5 5 5", down="M9 4v10m-5-5 5 5 5-5", stop="M4 4h10v10H4z", chat="M3 3h12v9H7l-4 3V3Z",
    copy="M6 6h9v9H6zM12 6V3H3v9h3", tool="m6 5-4 4 4 4m6-8 4 4-4 4M10 3 8 15", check="m4 9 3 3 7-7",
    attach="m7 11 5-5a1.5 1.5 0 0 1 2 2l-6 6a3 3 0 1 1-4-4l7-7a1 1 0 0 1 2 0", mic="M7 4a2 2 0 0 1 4 0v5a2 2 0 0 1-4 0zM4 8v1a5 5 0 0 0 10 0V8M9 14v3m-3 0h6", voice="M2 8v2m3-5v8m4-11v14m4-11v8m3-5v2", reset="M3 10a6 6 0 1 0 1-5L2 7m0-4v4h4",
    muted="M7 4a2 2 0 0 1 4 0v3M7 7v2a2 2 0 0 0 2 2M4 8v1a5 5 0 0 0 8 4m2-4V8M9 14v3m-3 0h6M2 2l14 14",
    speaker="M2 7h3l4-3v10l-4-3H2zM12 6a4 4 0 0 1 0 6m2-8a7 7 0 0 1 0 10", hangup="M2 10a9 9 0 0 1 14 0v2a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1v-2a10 10 0 0 0-6 0v2a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1Z",
    user="M12 5a3 3 0 1 1-6 0 3 3 0 0 1 6 0ZM3.5 16v-1a5.5 5.5 0 0 1 11 0v1", assistant="M9 2q1 6 7 7-6 1-7 7-1-6-7-7 6-1 7-7Z",
)
const WEBCATEGORIES = ("Tools", "Extensions", "Interfaces", "Observability", "Core")
const WEBCOMMANDS = (
    (name="/new", description="Start a new session", value="/new "), (name="/switch", description="Switch to a session", value="/switch "),
    (name="/fork", description="Branch the current history", value="/fork "), (name="/resume", description="Restore saved history", value="/resume "),
    (name="/model", description="Choose a model", value="/model "), (name="/thinking", description="Set thinking effort", value="/thinking "),
    (name="/skills", description="Select instruction resources", value="/skills "),
    (name="/agents", description="Inspect running agents", value="/agents"), (name="/cancel", description="Stop the selected run", value="/cancel"),
    (name="/compact", description="Append a context summary", value="/compact "), (name="/settings", description="Inspect model configuration", value="/settings"),
    (name="/fastmodel", description="Set the Fast model", value="/fastmodel "), (name="/fastthinking", description="Set Fast thinking effort", value="/fastthinking "),
    (name="/themes", description="Choose a theme", value="/themes"),
    (name="/reset-ui", description="Clear display overrides", value="/reset-ui"), (name="/help", description="Show available commands", value="/help"),
)

webhtml(value) = sprint(show, MIME"text/html"(), @htl("$value"))
webicon(name::Symbol) = @htl("<svg viewBox='0 0 18 18' aria-hidden='true'><path d=$(getproperty(WEBICONS, name))></path></svg>")
webisrunning(status) = status ∈ ("Running", "Streaming", "Scheduled", "Queued", "Stopping")
webmatches(query, values...) = occursin(lowercase(query), lowercase(join(string.(values), " ")))

function webcopy(text, style, label; caption="")
    @htl("<button class=$style aria-label=$label data-action='copy' data-copy=$(string(text))>$(webicon(:copy))$caption</button>")
end

webmarkdown(text::AbstractString) = webblock(Markdown.parse(text))
webblock(value::Markdown.MD) = webblock.(value.content)
webblock(values::AbstractVector) = webblock.(values)
webblock(value::Markdown.Paragraph) = @htl("<p>$(webinline(value.content))</p>")
webblock(value::Markdown.BlockQuote) = @htl("<blockquote>$(webblock(value.content))</blockquote>")
webblock(::Markdown.HorizontalRule) = @htl("<hr>")

function webblock(value::Markdown.Header{level}) where level
    tag = Symbol("h", min(level + 1, 6))
    @htl("<$tag>$(webinline(value.text))</$tag>")
end

function webblock(value::Markdown.Code)
    language = isempty(value.language) ? "code" : value.language
    @htl("<div class='code-block'><div class='code-heading'>$language$(webcopy(value.code, "copy-code", "Copy code"; caption="Copy"))</div><pre><code>$(value.code)</code></pre></div>")
end

function webblock(value::Markdown.List)
    tag = Markdown.isordered(value) ? :ol : :ul
    @htl("<$tag>$([@htl("<li>$(webblock(item))</li>") for item in value.items])</$tag>")
end

function webblock(value::Markdown.Table)
    headings = [@htl("<th>$(webinline(cell))</th>") for cell in first(value.rows)]
    rows = [@htl("<tr>$([@htl("<td>$(webinline(cell))</td>") for cell in row])</tr>") for row in Iterators.drop(value.rows, 1)]
    @htl("<div class='table-scroll'><table><thead><tr>$headings</tr></thead><tbody>$rows</tbody></table></div>")
end

function webblock(value::Markdown.Admonition)
    @htl("<aside class='markdown-note'><strong>$(value.title)</strong>$(webblock(value.content))</aside>")
end

function webblock(value::Markdown.Footnote)
    @htl("<aside class='markdown-note'><strong>[$(value.id)]</strong>$(webblock(value.text))</aside>")
end

webblock(value) = @htl("<p>$(string(value))</p>")
webinline(values::AbstractVector) = webinline.(values)
webinline(value::Union{AbstractString,Symbol,Number}) = string(value)
webinline(value::Markdown.Bold) = @htl("<strong>$(webinline(value.text))</strong>")
webinline(value::Markdown.Italic) = @htl("<em>$(webinline(value.text))</em>")
webinline(value::Markdown.Code) = @htl("<code>$(value.code)</code>")
webinline(::Markdown.LineBreak) = @htl("<br>")
webinline(value::Markdown.LaTeX) = @htl("<code>$(value.formula)</code>")
webinline(value::Markdown.Footnote) = @htl("<sup>[$(value.id)]</sup>")
webinline(value) = string(value)

function webinline(value::Markdown.Link)
    url = occursin(r"^https?://"i, value.url) ? value.url : nothing
    @htl("<a href=$url target='_blank' rel='noopener noreferrer'>$(webinline(value.text))</a>")
end

function webinline(value::Markdown.Image)
    url = occursin(r"^https?://"i, value.url) ? value.url : nothing
    @htl("<a href=$url target='_blank' rel='noopener noreferrer'>$(value.alt)</a>")
end

function webtitle(session)
    fallback = startswith(session.id, "session-") ? "New session" : get(session, :title, session.id)
    webtitle(session.events, fallback)
end

function websession(session, active)
    title = webtitle(session)
    preview = startswith(session.id, "session-") ? session.status : "$(session.id) · $(session.status)"
    indicator = webisrunning(session.status) ? @htl("<span class='session-live' aria-label='Running'></span>") : nothing
    @htl("<button class='session-button' aria-current=$(string(session.id == active)) data-action='session' data-session=$(session.id) title=$title>$(webicon(:chat))<span class='session-name'>$title<span class='session-preview'>$preview</span></span>$indicator</button>")
end

function websessions(sessions, active, query)
    visible = filter(session -> webmatches(query, webtitle(session), session.id), sessions)
    isempty(visible) ? @htl("<p class='no-sessions'>No sessions found.</p>") : [websession(session, active) for session in visible]
end

function webmessage(event, model; files=(), session="")
    isuser = event.type == "UserMessage"
    role = isuser ? :user : :assistant
    speaker = isuser ? "Your message" : "Assistant response"
    copy = webcopy(event.content, "message-copy", isuser ? "Copy your message" : "Copy response")
    metadata = isuser ? "You" : @htl("<span class='message-meta'>$(model.id)</span>")
    body = isempty(event.content) ? nothing : webmarkdown(string(event.content))
    @htl("<article class=$("message $role") aria-label=$speaker data-message-type=$(event.type)><div class='message-avatar'>$(webicon(role))</div><div class='message-main'><div class='message-heading'>$metadata$copy</div><div class='content-body'>$body$(webfiles(files, session))</div></div></article>")
end

webmessage(::Val{:UserMessage}, event, model, index, session) = webmessage(event, model; files=get(get(session, :files, Dict()), index, ()), session=session.id)
webmessage(::Val{:FinalResponse}, event, model, index, session) = webmessage(event, model)
webmessage(::Val{:ActionResult}, event, model, index, session) = webpanel(event.content, session.id)

function webmessage(::Val, event, model, index, session)
    label = get((ToolRequests="Tool activity", ToolsCompleted="Tool results", ContextChanged="Context updated"), Symbol(event.type), event.type)
    @htl("<details class='tool-message' data-event-index=$index><summary>$(webicon(:tool))$label<span class='tool-count'>View details</span></summary><pre>$(string(event.content))</pre></details>")
end

asseturl(session, asset) = "/assets/$(HTTP.escapeuri(session))/$(asset.id)"

function webfiles(files, session)
    isempty(files) ? nothing : @htl("<div class='sent-files'>$([webfile(file, session) for file in files])</div>")
end

function webfile(asset, session)
    url = asseturl(session, asset)
    preview = isimage(asset) ? @htl("<img src=$url alt=$(asset.name) loading='lazy' decoding='async'>") : nothing
    @htl("<a class='sent-file' href=$url target='_blank' rel='noopener'>$preview<span>$(asset.name)</span></a>")
end

function weboutput(asset::Asset, session)
    if asset.mime == "text/html"
        @htl("<iframe class='agent-view' sandbox='allow-scripts' src=$(asseturl(session, asset)) loading='lazy' referrerpolicy='no-referrer' title='Agent view'></iframe>")
    elseif isimage(asset)
        @htl("<img class='agent-image' src=$(asseturl(session, asset)) alt=$(asset.name) loading='lazy' decoding='async'>")
    else
        webfile(asset, session)
    end
end
weboutput(text::String, session) = webmarkdown(text)
webpanel(content, session) = @htl("<section class='inline-output content-body' aria-label='Output'>$(weboutput(content, session))</section>")

function webtimeline(session, model, display, chat=session.id)
    items = Pair{String,String}[]
    source = merge(session, (; id=chat))
    outputs = sort(display.inline; by=output -> output.anchor)
    position = 1
    for index in 0:length(session.events)
        if index > 0
            event = session.events[index]
            push!(items, "message-$(session.id)-$index" => webhtml(webmessage(Val(Symbol(event.type)), event, model, index, source)))
        end
        while position <= length(outputs) && (outputs[position].anchor <= index || index == length(session.events))
            output = outputs[position]
            html = webpanel(output.content, chat)
            push!(items, string(output.id) => webhtml(html))
            position += 1
        end
    end
    [(; id, html) for (id, html) in items]
end

function webstream(turn)
    id = "message-stream-$(turn.id)"
    html = @htl("<article id=$id class='message assistant' aria-label='Assistant response' hidden=$(isempty(turn.streaming))><div class='message-avatar'>$(webicon(:assistant))</div><div class='stream-text content-body'><span data-stream>$(turn.streaming)</span><span class='streaming-cursor' aria-label='Streaming'></span></div></article>")
    (; id, html=webhtml(html))
end

function webpanels(display, session)
    map(display.panels) do (name, output)
        html = @htl("<section class='content-body' aria-label=$name>$(weboutput(output.content, session))</section>")
        (; id=string(output.id), name=string(name), html=webhtml(html))
    end
end

webcomponentfilter(::Val, component) = true
webcomponentfilter(::Val{:Enabled}, component) = component.enabled
webcomponentfilter(::Val{:Disabled}, component) = !component.enabled

function webcomponent(component)
    required = component.required ? @htl("<span class='required-label'>Required</span>") : nothing
    title = component.required ? component.reason : "$(component.enabled ? "Disable" : "Enable") $(component.name)"
    emblem = first(component.id, 2)
    @htl("""<div class="component-row" data-component=$(component.id) data-enabled=$(string(component.enabled))>
      <div class="component-emblem" aria-hidden="true">$emblem</div>
      <div class="component-info"><h3 class="component-name">$(component.name)<span class="component-id">$(component.id)</span></h3><p class="component-description">$(component.description)</p><details class="component-details"><summary>Details</summary><p>Role: $(component.id)</p><p>$(component.reason)</p></details></div>
      <div class="component-control">$required<button class="component-switch" role="switch" aria-checked=$(string(component.enabled)) aria-label=$(component.name) title=$title disabled=$(component.required) data-action="component"></button></div>
    </div>""")
end

function webcomponents(components, query, choice)
    visible = filter(component -> webmatches(query, component.name, component.id, component.description, component.category) && webcomponentfilter(Val(Symbol(choice)), component), components)
    categories = sort(unique(component.category for component in visible); by=category -> (something(findfirst(==(category), WEBCATEGORIES), length(WEBCATEGORIES) + 1), category))
    groups = map(categories) do category
        entries = filter(component -> component.category == category, visible)
        @htl("<div class='component-group'>$category<span>$(length(entries))</span></div>$(webcomponent.(entries))")
    end
    empty = isempty(query) ? "No $(lowercase(choice)) components." : "No components match “$(query)”."
    isempty(groups) ? @htl("<div class='catalogue-empty'>$empty</div>") : groups
end

webfilters(choice) = [@htl("<button aria-pressed=$(string(name == choice)) data-action='filter' data-filter=$name>$name</button>") for name in ("All", "Enabled", "Disabled")]

function webcommands(query)
    commands = filter(command -> webmatches(query, command.name, command.description), WEBCOMMANDS)
    buttons = [@htl("<button class='command-option' data-action='command' data-command=$(command.value)><code>$(command.name)</code><span>$(command.description)</span></button>") for command in commands]
    isempty(buttons) ? @htl("<p class='catalogue-empty'>No commands found.</p>") : buttons
end

webusage(::Nothing) = ""
function webusage(usage)
    cached = usage.cached > 0 ? " · $(usage.cached) cached" : ""
    usage.input + usage.output > 0 ? "$(usage.input) in · $(usage.output) out$cached" : ""
end

function webrunline(session)
    active = length(get(session, :pending, ()))
    label = active > 1 && session.status == "Running" ? "$active running" : session.status
    @htl("<span class='run-state'><span class='status-dot' id='run-dot' data-status=$(session.status)></span><span id='run-status'>$label</span></span><span id='usage' class='usage'>$(webusage(get(session, :usage, nothing)))</span>")
end

webdisplay(session) = something(get(session, :display, nothing), (; inline=BrowserOutput[], panels=Pair{Symbol,BrowserOutput}[]))

function webviews(snapshot; sessionquery="", componentquery="", componentfilter="All", commandquery="")
    sessions = Dict(session.id => session for session in snapshot.sessions)
    selected = get(sessions, snapshot.active, emptywebsession(snapshot.active))
    title = webtitle(selected)
    subtitle = title == selected.id || startswith(selected.id, "session-") ? "" : selected.id
    modelname = isempty(snapshot.model.id) ? "Choose model" : snapshot.model.id
    display = webdisplay(selected)
    timeline = webtimeline(selected, snapshot.model, display)
    for turn in get(selected, :turns, ())
        append!(timeline, webtimeline(turn, snapshot.model, webdisplay(turn), selected.id))
        webisrunning(turn.status) && push!(timeline, webstream(turn))
    end
    panels = webpanels(display, selected.id)
    streaming = selected.streaming isa String ? selected.streaming : ""
    patches = (
        "sessions" => websessions(snapshot.sessions, selected.id, sessionquery),
        "component-list" => webcomponents(snapshot.components, componentquery, componentfilter), "component-filters" => webfilters(componentfilter), "command-list" => webcommands(commandquery),
        "session-title" => title, "session-id" => subtitle, "model-name" => modelname, "run-line" => webrunline(selected),
        "model-protocol" => (isempty(snapshot.model.protocol) ? "" : "Protocol: $(snapshot.model.protocol)"),
        "component-count" => length(snapshot.components), "session-count" => length(snapshot.sessions), "catalogue-total" => length(snapshot.components),
        "enabled-count" => "$(count(component -> component.enabled, snapshot.components)) enabled",
    )
    (; active=selected.id, running=webisrunning(selected.status), title, model=snapshot.model, timeline, panels, streaming,
        screen=get(snapshot, :screen, false), assets=get(snapshot, :assets, false), interactions=get(snapshot, :interactions, ()),
        access=get(snapshot, :access, nothing), devices=get(snapshot, :devices, ()), terminal=get(snapshot, :terminal, false), patches=Dict(id => webhtml(content) for (id, content) in patches))
end

function webthemegroup(light, current)
    options = [@htl("<option value=$(theme.name) selected=$(theme == current)>$(themelabel(theme))</option>") for theme in themes(light)]
    @htl("<optgroup label=$(themegroup(light))>$options</optgroup>")
end

function webpage(paired=false; theme=first(Tachikoma.ALL_THEMES))
    "<!doctype html>\n" * webhtml(@htl("""
<html lang="en" data-theme=$(theme.name)>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <meta name="theme-color" content=$(webcolor(theme.bg))>
  <title>Julia Forever</title>
  <link rel="icon" href=$(webfavicon(theme))>
  <link rel="stylesheet" href="/themes.css">
  <link rel="stylesheet" href="/style.css">
  <link rel="modulepreload" href="/themes.js">
  <link rel="modulepreload" href="/composer.js">
  <link rel="modulepreload" href="/workspace.js">
  <link rel="modulepreload" href="/audio.js">
  <script type="module" src="/app.js"></script>
</head>
<body data-paired=$(paired ? "true" : nothing)>
  <a class="skip-link" href=$(paired ? "#transcript" : "#message")>$(paired ? "Skip to conversation" : "Skip to message")</a>
  <main class="pair-required" id="pair-required" hidden><h1>Pair this browser</h1><p role="status" id="pair-message"></p></main>
  <div class="app-shell">
    <aside class="sidebar" id="sidebar" aria-label="Sessions">
      <div class="brand"><span class="brand-mark" aria-hidden="true">jf<span>_</span></span><span>Julia Forever</span><button class="icon-button mobile-only" id="close-sidebar" aria-label="Close sessions">$(webicon(:close))</button></div>
      <button class="new-session" id="new-session" aria-label="New session"><span>$(webicon(:plus))</span><span>New session</span><kbd>⌘ N</kbd></button>
      <label class="session-search"><span>$(webicon(:search))</span><input id="session-search" type="search" aria-label="Search sessions" autocomplete="off"></label>
      <div class="section-label"><span>Sessions</span><span id="session-count">0</span></div>
      <nav class="session-list" id="sessions" aria-label="Conversations"></nav>
      <div class="sidebar-bottom">
        <button class="navigation-button" id="components-button" aria-label="Components"><span>$(webicon(:components))</span><span>Components</span><span class="count-badge" id="component-count">—</span></button>
        <button class="navigation-button" id="commands-button"><span>$(webicon(:command))</span><span>Commands</span><kbd>⌘ K</kbd></button>
        <div class="connection"><span class="status-dot" id="connection-dot" data-status="connecting"></span><span id="connection-label">Connecting</span></div>
      </div>
    </aside>
    <button id="sidebar-scrim" class="sidebar-scrim" aria-label="Close sessions" hidden></button>
    <main class="workspace" id="main">
      <header class="topbar">
        <button class="icon-button mobile-only" id="open-sidebar" aria-label="Open sessions">$(webicon(:sidebar))</button>
        <div class="session-heading"><h1 id="session-title"></h1><span class="session-id" id="session-id"></span></div>
        <div class="topbar-actions">
          <div class="pair-presence" id="pair-presence" hidden></div>
          $(paired ? @htl("<button id='pair-themes' class='icon-button' type='button' aria-label='Themes' title='Themes'>$(webicon(:theme))</button>") : nothing)
          <button id="model-button" class="model-button" aria-label="Model settings"><span class="model-dot"></span><span id="model-name"></span><span>$(webicon(:chevron))</span></button>
          <button id="reset-workspace" class="icon-button" type="button" aria-label="Reset view" title="Reset view" hidden>$(webicon(:reset))</button>
          <button class="icon-button mobile-only" id="mobile-components" aria-label="Components">$(webicon(:components))</button>
        </div>
      </header>
      <div class="notice-bar" id="notice-bar" role="status" hidden></div>
      <section class="live-call" id="live-call" aria-label="Live voice" hidden>
        <div class="live-header">
          <span class="live-symbol">$(webicon(:voice))</span><span id="call-status" role="status"></span>
          <button type="button" id="enable-audio" aria-label="Enable audio" title="Enable audio" hidden>$(webicon(:speaker))</button>
          <button type="button" id="mute-call" aria-label="Mute microphone" title="Mute microphone" aria-pressed="false" disabled>$(webicon(:mic))$(webicon(:muted))</button>
          <button type="button" id="end-call" aria-label="End call" title="End call">$(webicon(:hangup))</button>
        </div>
        <div id="call-captions" class="call-captions" role="log" aria-live="polite"></div>
      </section>
      <section class="transcript" id="transcript" aria-label="Conversation" tabindex="0">
        <div class="messages" id="conversation-content" hidden><div id="messages"></div><article id="streaming" class="message assistant" aria-label="Assistant response" hidden><div class="message-avatar">$(webicon(:assistant))</div><div class="stream-text content-body"><span id="stream-text"></span><span class="streaming-cursor" aria-label="Streaming"></span></div></article><div id="outbox" aria-live="polite"></div></div>
        <div class="screen-panels" id="screen-panels" hidden></div>
      </section>
      <button class="jump-bottom" id="jump-bottom" aria-label="Jump to latest message" title="Jump to latest message" hidden>$(webicon(:down))</button>
      <footer class="composer-area">
        <div class="run-line" id="run-line"></div>
        <form class="composer" id="composer">
          <label class="visually-hidden" for="message">Message</label>
          <textarea id="message" name="prompt" rows="1" spellcheck="false" autocomplete="off"></textarea>
          <input id="attachment-input" type="file" multiple hidden>
          <ul id="draft-files" class="draft-files" aria-label="Draft attachments" hidden></ul>
          <div class="composer-toolbar">
            <button class="composer-control" id="composer-commands" type="button" aria-label="Open commands" title="Commands">$(webicon(:command))</button>
            <button class="composer-control" id="attach-file" type="button" aria-label="Attach files" title="Attach files" hidden>$(webicon(:attach))</button>
            <button class="composer-control" id="dictate-button" type="button" aria-label="Dictate" title="Dictate" aria-pressed="false" hidden>$(webicon(:mic))</button>
            <button class="composer-control" id="voice-button" type="button" aria-label="Live voice" title="Live voice" aria-pressed="false" hidden>$(webicon(:voice))</button>
            <div class="send-controls"><button class="stop-button" id="stop-button" type="button" aria-label="Stop run" hidden>$(webicon(:stop))</button><button class="send-button" id="send-button" type="submit" aria-label="Send message" disabled>$(webicon(:up))</button></div>
          </div>
        </form>
        <div class="composer-caption"><span id="composer-context" role="status"></span><button class="icon-button" id="cancel-dictation" type="button" aria-label="Cancel dictation" title="Cancel dictation" hidden>$(webicon(:close))</button></div>
      </footer>
    </main>
  </div>
  <dialog class="component-dialog" id="components-dialog" aria-labelledby="components-title">
    <header class="dialog-header"><h2 id="components-title">Components <span id="catalogue-total"></span></h2><button class="icon-button" id="close-components" aria-label="Close components">$(webicon(:close))</button></header>
    <div class="catalogue-controls"><label class="catalogue-search"><span>$(webicon(:search))</span><input id="component-search" type="search" aria-label="Search components" autocomplete="off"></label><div class="catalogue-filters" id="component-filters" aria-label="Filter components"></div></div>
    <div class="catalogue-list" id="component-list" aria-live="polite"></div>
    <footer class="catalogue-footer"><span class="status-dot"></span><span>Changes apply to new runs.</span><span id="enabled-count"></span></footer>
  </dialog>
  <dialog class="command-dialog" id="commands-dialog" aria-labelledby="commands-title">
    <header class="palette-search"><span>$(webicon(:search))</span><label class="visually-hidden" for="command-search" id="commands-title">Commands</label><input id="command-search" aria-label="Search commands" autocomplete="off"><button class="icon-button" id="close-commands" aria-label="Close commands">$(webicon(:close))</button></header>
    <div class="command-list" id="command-list"></div>
  </dialog>
  <dialog class="settings-dialog" id="model-dialog" aria-labelledby="model-title">
    <form id="model-form"><header class="dialog-header"><h2 id="model-title">Model</h2><button class="icon-button" id="close-model" type="button" aria-label="Close model settings">$(webicon(:close))</button></header><div class="settings-body"><label for="model-input">Model ID</label><input id="model-input" name="model" autocomplete="off" required><p id="model-protocol"></p><p>Applies to new runs.</p></div><footer class="settings-footer"><button class="primary-button" type="submit">Save model</button></footer></form>
  </dialog>
  <dialog class="settings-dialog" id="themes-dialog" aria-labelledby="themes-title">
    <form id="themes-form">
      <header class="dialog-header"><h2 id="themes-title">Themes</h2><button class="icon-button" type="button" id="close-themes" aria-label="Close themes">$(webicon(:close))</button></header>
      <div class="settings-body"><select id="theme-select" aria-label="Theme">$(paired ? @htl("<option value=''>Follow terminal</option>") : nothing)$(webthemegroup(false, theme))$(webthemegroup(true, theme))</select></div>
      <footer class="settings-footer"><button class="primary-button" type="submit">Apply</button></footer>
    </form>
  </dialog>
  <dialog class="settings-dialog attachment-dialog" id="attachment-dialog" aria-labelledby="attachment-title">
    <header class="dialog-header"><h2 id="attachment-title">Attachment</h2><button type="button" class="icon-button" id="close-attachment" aria-label="Close preview">$(webicon(:close))</button></header><div id="attachment-preview"></div>
  </dialog>
  <div class="toast" id="toast" role="status" hidden></div>
  <div class="visually-hidden" id="announcements" role="status" aria-live="polite"></div>
</body>
</html>
    """))
end
