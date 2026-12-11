using HypertextLiteral: @htl
import Markdown

const WEBCATEGORIES = ("Tools", "Extensions", "Interfaces", "Observability", "Core")
const WEBCOMMANDS = Tuple((; name="/$name", description=specification.description,
    value="/$name" * (specification.argument === nothing ? "" : " "))
    for (name, specification) in pairs(COMMANDS) if !isempty(specification.description))

html(value) = sprint(show, MIME"text/html"(), @htl("$value"))
icon(name::Symbol) = @htl("<svg viewBox='0 0 18 18' aria-hidden='true'><use href='/icons.svg#$name'></use></svg>")

webisrunning(status) = status ∈ ("Running", "Streaming", "Scheduled", "Queued", "Stopping")
webmatches(query, values...) = occursin(lowercase(query), lowercase(join(values, " ")))

webcopy(text, style, label; caption="") = @htl("<button class=$style aria-label=$label data-action='copy' data-copy=$(string(text))>$(icon(:copy))$caption</button>")

webmarkdown(text::AbstractString) = block(Markdown.parse(text))
block(value::Markdown.MD) = block.(value.content)
block(values::AbstractVector) = block.(values)
block(value::Markdown.Paragraph) = @htl("<p>$(inline(value.content))</p>")
block(value::Markdown.BlockQuote) = @htl("<blockquote>$(block(value.content))</blockquote>")
block(::Markdown.HorizontalRule) = @htl("<hr>")

function block(value::Markdown.Header{level}) where level
    tag = Symbol("h", min(level + 1, 6))
    @htl("<$tag>$(inline(value.text))</$tag>")
end

function block(value::Markdown.Code)
    language = isempty(value.language) ? "code" : value.language
    @htl("<div class='code-block'><div class='code-heading'>$language$(webcopy(value.code, "copy-code", "Copy code"; caption="Copy"))</div><pre><code>$(value.code)</code></pre></div>")
end

function block(value::Markdown.List)
    tag = Markdown.isordered(value) ? :ol : :ul
    @htl("<$tag>$([@htl("<li>$(block(item))</li>") for item in value.items])</$tag>")
end

function block(value::Markdown.Table)
    headings = [@htl("<th>$(inline(cell))</th>") for cell in first(value.rows)]
    rows = [@htl("<tr>$([@htl("<td>$(inline(cell))</td>") for cell in row])</tr>") for row in Iterators.drop(value.rows, 1)]
    @htl("<div class='table-scroll'><table><thead><tr>$headings</tr></thead><tbody>$rows</tbody></table></div>")
end

block(value::Markdown.Admonition) = @htl("<aside class='markdown-note'><strong>$(value.title)</strong>$(block(value.content))</aside>")

block(value::Markdown.Footnote) = @htl("<aside class='markdown-note'><strong>[$(value.id)]</strong>$(block(value.text))</aside>")

block(value) = @htl("<p>$(string(value))</p>")
inline(values::AbstractVector) = inline.(values)
inline(value::Union{AbstractString,Symbol,Number}) = string(value)
inline(value::Markdown.Bold) = @htl("<strong>$(inline(value.text))</strong>")
inline(value::Markdown.Italic) = @htl("<em>$(inline(value.text))</em>")
inline(value::Markdown.Code) = @htl("<code>$(value.code)</code>")
inline(::Markdown.LineBreak) = @htl("<br>")
inline(value::Markdown.LaTeX) = @htl("<code>$(value.formula)</code>")
inline(value::Markdown.Footnote) = @htl("<sup>[$(value.id)]</sup>")
inline(value) = string(value)

inline(value::Markdown.Link) = webexternal(value.url, inline(value.text))
inline(value::Markdown.Image) = webexternal(value.url, value.alt)
function webexternal(url, content)
    href = occursin(r"^https?://"i, url) ? url : nothing
    @htl("<a href=$href target='_blank' rel='noopener noreferrer'>$content</a>")
end

function webtitle(session)
    fallback = startswith(session.id, "session-") ? "New session" : get(session, :title, session.id)
    webtitle(session.events, fallback)
end

function websession(session, active)
    title = webtitle(session)
    preview = startswith(session.id, "session-") ? session.status : "$(session.id) · $(session.status)"
    indicator = webisrunning(session.status) ? @htl("<span class='session-live' aria-label='Running'></span>") : nothing
    @htl("<button class='session-button' aria-current=$(string(session.id == active)) data-action='session' data-session=$(session.id) title=$title>$(icon(:chat))<span class='session-name'>$title<span class='session-preview'>$preview</span></span>$indicator</button>")
end

function websessions(sessions, active, query)
    visible = filter(session -> webmatches(query, webtitle(session), session.id), sessions)
    isempty(visible) ? @htl("<p class='no-sessions'>No sessions found.</p>") : [websession(session, active) for session in visible]
end

websource(::Nothing) = nothing
websource(source::VisualSource) = @htl("<div class='visual-source'>$(webexternal(source.url, source.label))</div>")

webvisual(text::SubString{String}, session, asset) = webmarkdown(text)
webvisual(problem::VisualProblem, session, asset) = @htl("<p class='visual-notice'>$(problem.message)</p>")

function webvisual(chart::Bars, session, asset)
    rows = map(chart.labels, chart.values) do label, value
        number = barvalue(value, chart.unit)
        @htl("<li><div class='visual-reading'><span>$label</span><strong>$number</strong></div><meter min='0' max=$(chart.scale) value=$value aria-label=$label aria-valuetext=$number></meter></li>")
    end
    @htl("<figure class='reply-visual reply-bars'><figcaption>$(chart.title)</figcaption><ul>$rows</ul>$(websource(chart.source))</figure>")
end

function webphoto(image, session, asset)
    stored = asset(Symbol(session), image.asset)
    if stored isa Asset && isimage(stored)
        url = asseturl(session, stored)
        label = "Open full-size image: " * image.caption
        @htl("<a class='visual-photo' href=$url target='_blank' rel='noopener' aria-label=$label><img src=$url alt=$(image.alt) decoding='async'></a>")
    else
        @htl("<p class='visual-notice'>Image unavailable. $(image.alt)</p>")
    end
end

function webvisual(gallery::Gallery, session, asset)
    items = map(gallery.images) do image
        @htl("<figure>$(webphoto(image, session, asset))<figcaption>$(image.caption)</figcaption>$(websource(image.source))</figure>")
    end
    @htl("<figure class='reply-visual reply-gallery'><figcaption>$(gallery.title)</figcaption><div class='visual-grid'>$items</div></figure>")
end

function webreply(text, session, asset)
    parts, tail = replyparts(text)
    (map(part -> webvisual(part, session, asset), parts), webmarkdown(tail))
end

function webstreamparts(text, session, asset)
    parts, tail = replyparts(text; live=true)
    map(part -> webvisual(part, session, asset), parts), tail
end

function webstreamcontent(text, session, asset)
    prefix, tail = webstreamparts(text, session, asset)
    (; html=html(prefix), text=tail)
end

function webmessage(event, model; files=(), session="", asset=Returns(nothing))
    isuser = event.type == "UserMessage"
    role = isuser ? :user : :assistant
    speaker = isuser ? "Your message" : "Assistant response"
    copy = webcopy(event.content, "message-copy", isuser ? "Copy your message" : "Copy response")
    metadata = isuser ? "You" : @htl("<span class='message-meta'>$(model.id)</span>")
    body = isuser ? webmarkdown(event.content) : webreply(event.content, session, asset)
    @htl("<article class=$("message $role") aria-label=$speaker data-message-type=$(event.type)><div class='message-avatar'>$(icon(role))</div><div class='message-main'><div class='message-heading'>$metadata$copy</div><div class='content-body'>$body$(webfiles(files, session))</div></div></article>")
end

webmessage(::Val{:UserMessage}, event, model, index, session, asset) = webmessage(event, model; files=get(get(session, :files, Dict()), index, ()), session=session.id)
webmessage(::Val{:FinalResponse}, event, model, index, session, asset) = webmessage(event, model; session=session.id, asset)
webmessage(::Val{:ActionResult}, event, model, index, session, asset) = webpanel(event.content, session.id)

function webmessage(::Val{:ToolRequests}, event, model, index, session, asset)
    prose = get(event, :prose, "")
    activity = webmessage(Val(:ToolActivity), merge(event, (; content=lstrip(chopprefix(event.content, prose)))), model, index, session, asset)
    isempty(prose) ? activity : (webmessage((; event.type, content=prose), model; session=session.id, asset), activity)
end

function webmessage(::Val, event, model, index, session, asset)
    label = get((ToolRequests="Tool activity", ToolsCompleted="Tool results", ContextSelection="Context updated"), Symbol(event.type), event.type)
    @htl("<details class='tool-message' data-event-index=$index><summary>$(icon(:tool))$label<span class='tool-count'>View details</span></summary><pre>$(string(event.content))</pre></details>")
end

asseturl(session, asset) = "/assets/$(HTTP.escapeuri(session))/$(asset.id)"

webfiles(files, session) = isempty(files) ? nothing : @htl("<div class='sent-files'>$([webfile(file, session) for file in files])</div>")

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

function webtimeline(session, model, display, chat, asset)
    items = Pair{String,String}[]
    source = merge(session, (; id=chat))
    outputs = sort(display.inline; by=output -> output.anchor)
    position = 1
    for index in 0:length(session.events)
        if index > 0
            event = session.events[index]
            push!(items, "message-$(session.id)-$index" => html(webmessage(Val(Symbol(event.type)), event, model, index, source, asset)))
        end
        while position <= length(outputs) && (outputs[position].anchor <= index || index == length(session.events))
            output = outputs[position]
            content = webpanel(output.content, chat)
            push!(items, string(output.id) => html(content))
            position += 1
        end
    end
    [(; id, html=content) for (id, content) in items]
end

function webstream(turn, chat, asset)
    id = "message-stream-$(turn.id)"
    prefix, tail = webstreamparts(turn.streaming, chat, asset)
    content = @htl("<article id=$id class='message assistant' aria-label='Assistant response' hidden=$(isempty(turn.streaming))><div class='message-avatar'>$(icon(:assistant))</div><div class='stream-text content-body'><div data-stream-prefix>$prefix</div><span data-stream-tail>$tail</span><span class='streaming-cursor' aria-label='Streaming'></span></div></article>")
    (; id, html=html(content))
end

function webpanels(display, session)
    map(display.panels) do (name, output)
        content = @htl("<section class='content-body' aria-label=$name>$(weboutput(output.content, session))</section>")
        (; id=string(output.id), name=string(name), html=html(content))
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

function webviews(snapshot; sessionquery="", componentquery="", componentfilter="All", commandquery="", asset=Returns(nothing))
    index = something(findfirst(session -> session.id == snapshot.active, snapshot.sessions), 0)
    selected = get(() -> emptywebsession(snapshot.active), snapshot.sessions, index)
    title = webtitle(selected)
    subtitle = title == selected.id || startswith(selected.id, "session-") ? "" : selected.id
    modelname = isempty(snapshot.model.id) ? "Choose model" : snapshot.model.id
    display = webdisplay(selected)
    timeline = webtimeline(selected, snapshot.model, display, selected.id, asset)
    for turn in get(selected, :turns, ())
        append!(timeline, webtimeline(turn, snapshot.model, webdisplay(turn), selected.id, asset))
        webisrunning(turn.status) && push!(timeline, webstream(turn, selected.id, asset))
    end
    panels = webpanels(display, selected.id)
    streaming = webstreamcontent(selected.streaming isa String ? selected.streaming : "", selected.id, asset)
    patches = (
        "sessions" => websessions(snapshot.sessions, selected.id, sessionquery),
        "component-list" => webcomponents(snapshot.components, componentquery, componentfilter), "component-filters" => webfilters(componentfilter), "command-list" => webcommands(commandquery),
        "session-title" => title, "session-id" => subtitle, "model-name" => modelname, "run-line" => webrunline(selected),
        "model-protocol" => (isempty(snapshot.model.protocol) ? "" : "Protocol: $(snapshot.model.protocol)"),
        "component-count" => length(snapshot.components), "session-count" => length(snapshot.sessions), "catalogue-total" => length(snapshot.components),
        "enabled-count" => "$(count(component -> component.enabled, snapshot.components)) enabled",
    )
    (; active=selected.id, running=webisrunning(selected.status), title, model=snapshot.model, timeline, panels, streaming,
        screen=get(snapshot, :screen, false), assets=get(snapshot, :assets, false), interactions=get(snapshot, :interactions, ()), patches=Dict(id => html(content) for (id, content) in patches))
end

function webthemegroup(light, current)
    options = [@htl("<option value=$(theme.name) selected=$(theme == current)>$(themelabel(theme))</option>") for theme in themes(light)]
    @htl("<optgroup label=$(themegroup(light))>$options</optgroup>")
end

function webpage(remote=false; theme=first(ALL_THEMES))
    replace(WEBASSETS["index.html"].content,
        "{{theme}}" => html(@htl("<html lang='en' data-theme=$(theme.name)>")),
        "{{color}}" => html(@htl("<meta name='theme-color' content=$(webcolor(theme.bg))>")),
        "{{icon}}" => html(@htl("<link rel='icon' href=$(webfavicon(theme))>")),
        "{{body}}" => html(@htl("<body data-remote=$(remote ? "true" : nothing)>")),
        "{{themes}}" => html((webthemegroup(false, theme), webthemegroup(true, theme))))
end
