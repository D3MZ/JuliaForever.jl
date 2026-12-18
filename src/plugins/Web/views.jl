using HypertextLiteral: @htl
import Markdown

const WEBCATEGORIES = ("Tools", "Extensions", "Interfaces", "Observability", "Core")
const WEBCOMMANDS = Tuple((; name="/$name", description=specification.description)
    for (name, specification) in pairs(COMMANDS) if !isempty(specification.description))

function webcommands(snapshot)
    commands = collect(WEBCOMMANDS)
    push!(commands, (; name="/components", description="Plugins"),
                    (; name="/controls", description="Open controls"))
    get(snapshot, :assets, false) && push!(commands, (; name="/attach", description="Attach files"))
    for action in get(snapshot, :interactions, ())
        name = get((dictation="/dictate", live_voice="/voice"), Symbol(action.id), nothing)
        name === nothing || push!(commands, (; name, description=action.label))
    end
    commands
end

html(value) = sprint(show, MIME"text/html"(), @htl("$value"))
icon(name::Symbol) = @htl("<svg viewBox='0 0 18 18' aria-hidden='true'><use href='/icons.svg#$name'></use></svg>")

webmatches(query, values...) = occursin(lowercase(query), lowercase(join(values, " ")))

webcopy(text, style, label; caption="") = @htl("<button class=$style aria-label=$label data-action='copy' data-copy=$(string(text))>$(icon(:copy))$caption</button>")

webmarkdown(text::AbstractString) = block(Markdown.parse(text))
block(value::Markdown.MD) = block.(value.content)
block(values::AbstractVector) = block.(values)
block(value::Markdown.Paragraph) = @htl("<p>$(inline(value.content))</p>")
block(value::Markdown.BlockQuote) = @htl("<blockquote>$(block(value.content))</blockquote>")
block(::Markdown.HorizontalRule) = @htl("<hr>")

function block(value::Markdown.Header{level}) where level
    tag = Symbol("h", min(level, 6))
    @htl("<$tag>$(inline(value.text))</$tag>")
end

function block(value::Markdown.Code)
    language = isempty(value.language) ? "code" : value.language
    @htl("<div class='code-block'><div class='code-heading'>$language$(webcopy(value.code, "copy-code", "Copy code"; caption="Copy"))</div><pre><code>$(value.code)</code></pre></div>")
end

function block(value::Markdown.List)
    items = [@htl("<li>$(block(item))</li>") for item in value.items]
    Markdown.isordered(value) ? @htl("<ol start=$(value.ordered)>$items</ol>") : @htl("<ul>$items</ul>")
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
inline(value::Markdown.Strikethrough) = @htl("<del>$(inline(value.text))</del>")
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

webtitle(session) = session.title == session.id && startswith(session.id, "session-") ? "New session" : session.title

function websession(session, active)
    title = webtitle(session)
    preview = startswith(session.id, "session-") ? session.status : "$(session.id) · $(session.status)"
    indicator = webisrunning(session.status) ? @htl("<span class='session-live' aria-label='Running'></span>") : nothing
    @htl("<button class='session-button' aria-current=$(string(session.id == active)) data-action='session' data-session=$(session.id) title=$title>$(icon(:chat))<span class='session-name'>$title<span class='session-preview'>$preview</span></span>$indicator</button>")
end

websource(::Nothing) = nothing
websource(source::VisualSource) = @htl("<div class='visual-source'>$(webexternal(source.url, source.label))</div>")

webvisual(text::SubString{String}, session) = webmarkdown(text)

function webvisual(chart::Bars, session)
    rows = map(chart.labels, chart.values) do label, value
        number = barvalue(value, chart.unit)
        @htl("<li><div class='visual-reading'><span>$label</span><strong>$number</strong></div><meter min='0' max=$(chart.scale) value=$value aria-label=$label aria-valuetext=$number></meter></li>")
    end
    @htl("<figure class='reply-visual reply-bars'><figcaption>$(chart.title)</figcaption><ul>$rows</ul>$(websource(chart.source))</figure>")
end

function webphoto(image, session)
    url = asseturl(session, image.asset)
    label = "Open full-size image: " * image.alt
    @htl("<a class='visual-photo' href=$url target='_blank' rel='noopener' aria-label=$label><img src=$url alt=$(image.alt) decoding='async'></a>")
end

webcaption(::Nothing) = nothing
webcaption(text) = @htl("<figcaption>$text</figcaption>")

function webvisual(gallery::Gallery, session)
    items = map(gallery.images) do image
        @htl("<figure>$(webphoto(image, session))$(webcaption(image.caption))$(websource(image.source))</figure>")
    end
    @htl("<figure class='reply-visual reply-gallery'>$(webcaption(gallery.title))<div class='visual-grid'>$items</div></figure>")
end

function webreply(text, session; live=false)
    parts, tail = replyparts(text; live)
    map(part -> webvisual(part, session), parts), live ? tail : webmarkdown(tail)
end

richstream(text) = occursin(r"(?m)^[ \t]*(?:[-+>#]|\d+[.)])\s|[\n*`_\[|]", text)

# Julia Markdown treats an unfinished fence as a paragraph. Close it only
# in the display copy; replyparts already withholds partial visual payloads.
function streammarkdown(text)
    opener = nothing
    for fence in eachmatch(REPLY_FENCES, text)
        if isnothing(opener)
            opener = fence
        elseif closes(fence, opener)
            opener = nothing
        end
    end
    webmarkdown(isnothing(opener) ? text : string(text, "\n", opener.captures[1]))
end

function webstreambody(text, session)
    prefix, tail = webreply(text, session; live=true)
    richstream(tail) ? ((prefix, streammarkdown(tail)), "") : (prefix, tail)
end

function webstreamcontent(text, session)
    prefix, tail = webstreambody(text, session)
    (; html=html(prefix), text=tail)
end

function webmessage(event; files=(), session="")
    role, speaker, label, body = if event.type == "UserMessage"
        :user, "Your message", "Copy your message", webmarkdown(event.content)
    else
        :assistant, "Assistant response", "Copy response", webreply(event.content, session)
    end
    copy = webcopy(event.content, "message-copy", label)
    @htl("<article class=$("message $role") aria-label=$speaker data-message-type=$(event.type)><div class='content-body'>$body$(webfiles(files, session))</div>$copy</article>")
end

webmessage(event::UserMessage, index, session) = webmessage(jsonevent(event); files=attachments(event), session=session.id)
@nospecializeinfer webmessage(@nospecialize(event::FinalResponse), index, session) = webmessage((; type="FinalResponse", content=eventtext(event)); session=session.id)
webmessage(event::Followup, index, session) = webmessage(event.input, index, session)
webmessage(event::ActionResult, index, session) = webpanel(eventtext(event), session.id)
webmessage(::ActionResult{<:Contribution}, index, session) = nothing
function webmessage(event::ActionResult{<:RunResult}, index, session)
    id = string(event.value.session)
    if !any(child -> child.id == id && !isempty(child.events), session.threads)
        branch = webdetails("thread-$id", workername(id), webpanel(eventtext(event), session.id), event.value.status)
        @htl("<div class='tool-message thread'>$branch</div>")
    end
end
webmessage(event::JSONEvent, index, session) = webmessage(event; session=session.id)

function webdetails(id, label, body, suffix="")
    @htl("<details data-tool=$id><summary><span>$label</span><span class='tool-count'>$suffix</span></summary>$body</details>")
end

function webpayload(card)
    output = card.result === nothing ? "" : "\n\n" * resulttext(card.result)
    string(getfield(card.call, :name), '\n', payload(card), output)
end

function webpayload(view, row, deferred)
    deferred ? @htl("<pre data-payload=$("/tool/$(view.session)/$row")></pre>") : @htl("<pre>$(webpayload(view.cards[row]))</pre>")
end

function webcard(view, row, deferred)
    card = view.cards[row]
    webdetails(getfield(card.call, :id), cardtext(view, card), webpayload(view, row, deferred))
end

webtime(::Nothing) = nothing
function webtime(clock)
    isnothing(clock.stopped) ? activityparts(@htl("<span data-start-ms=$(clock.started ÷ 10^6)></span>")) : activitytime(clock, clock.stopped)
end

function webgroup(view, row, deferred)
    rows = view.groups[row]
    clock = get(view.clocks, groupkey(view, row), nothing)
    body = isone(length(rows)) ? webpayload(view, only(rows), deferred) : [webcard(view, i, deferred) for i in rows]
    webdetails("group-$row", grouplabel(view, rows), body, (callcount(rows), webtime(clock)))
end

@nospecializeinfer function webmessage(@nospecialize(event::ToolRequests), index, session)
    view = session.activity
    content = getfield(event, :content)
    message = isempty(content) ? nothing : webmessage((; type="ToolRequests", content); session=session.id)
    rows = view.rows[index]
    cards = session.grouped ? [webgroup(view, row, session.deferred) for row in rows if haskey(view.groups, row)] : [webcard(view, row, session.deferred) for row in rows]
    activity = isempty(cards) ? nothing : @htl("<div class='tool-message'>$cards</div>")
    (message, activity)
end

webmessage(event::ToolsCompleted, index, session) = nothing
# Nested tool receipts belong to the journal, not the inline output stream.
webmessage(::ActionResult{<:ToolExecution}, index, session) = nothing
function webmessage(event::Event, index, session)
    label = event isa ContextSelection ? "Context updated" : eventlabel(event)
    body = @htl("<pre>$(eventtext(event))</pre>")
    @htl("<div class='tool-message'>$(webdetails(index, label, body))</div>")
end

asseturl(session, id) = "/assets/$(HTTP.escapeuri(session))/$id"

webfiles(files, session) = isempty(files) ? nothing : @htl("<div class='sent-files'>$([webattachment(file, session) for file in files])</div>")
webattachment(asset, session) = mediatype(asset.mime) in ("video", "audio") ? weboutput(asset, session) : webfile(asset, session)

function webfile(asset, session)
    url = asseturl(session, asset.id)
    preview = mediatype(asset.mime) == "image" ? @htl("<img src=$url alt=$(asset.name) loading='lazy' decoding='async'>") : nothing
    @htl("<a class='sent-file' href=$url target='_blank' rel='noopener'>$preview<span>$(asset.name)</span></a>")
end

function weboutput(asset::Asset, session)
    url, kind = asseturl(session, asset.id), mediatype(asset.mime)
    if kind == "text/html"
        @htl("<iframe class='agent-view' sandbox='allow-scripts' src=$url loading='lazy' referrerpolicy='no-referrer' title=$(asset.name)></iframe>")
    elseif kind == "application/pdf"
        @htl("<iframe class='agent-view' src=$url loading='lazy' referrerpolicy='no-referrer' title=$(asset.name)></iframe>")
    elseif kind == "image"
        @htl("<img class='agent-image' src=$url alt=$(asset.name) loading='lazy' decoding='async'>")
    elseif kind == "video"
        @htl("<video class='agent-media' src=$url controls playsinline preload='metadata' aria-label=$(asset.name)></video>")
    elseif kind == "audio"
        @htl("<audio class='agent-media' src=$url controls preload='metadata' aria-label=$(asset.name)></audio>")
    else
        webfile(asset, session)
    end
end
weboutput(text::String, session) = webmarkdown(text)
webdownload(::String, session) = nothing
function webdownload(asset::Asset, session)
    url = asseturl(session, asset.id) * "?download"
    label = "Download $(asset.name)"
    @htl("<a class='output-download' href=$url download=$(asset.name) title=$label aria-label=$label>$(icon(:download))</a>")
end

webpanel(content, session) = @htl("<section class='inline-output content-body' aria-label='Output'>$(webdownload(content, session))$(weboutput(content, session))</section>")

function weboutputs(session, named)
    display = webdisplay(session)
    panels = (output for (_, output) in named if output.session === Symbol(session.id))
    isempty(panels) ? display.inline : foldl(push!, panels; init=copy(display)).inline
end

webactivity(events) = nothing
function webactivity(events::SessionEvents)
    source = events.source
    (; source, session=source.id, transcript(source)..., activity()...)
end

function webtimeline(session, named, chat, grouped, deferred=false)
    items = @NamedTuple{id::String, html::String, turn::String}[]
    inherited = get(session, :inherited, 0)
    activity = get(() -> webactivity(session.events), session, :activity)
    source = (; id=chat, activity, grouped, deferred, threads=get(session, :threads, ()))
    history = activity === nothing ? session.events : activity.source.history
    outputs = weboutputs(session, named)
    position = Ref(1)
    function panels(index, turn)
        while position[] <= length(outputs) && outputs[position[]].anchor <= index
            output = outputs[position[]]
            push!(items, (; id=string(output.id), html=html(webpanel(output.content, chat)), turn))
            position[] += 1
        end
    end
    panels(inherited, session.id)
    turn = passages(session.id, history, inherited) do event, index, turn
        @nospecialize event
        content = html(webmessage(event, index, source))
        isempty(content) || push!(items, (; id="message-$(session.id)-$index", html=content, turn))
        panels(index, turn)
    end
    panels(typemax(Int), turn)
    # The journal can publish the answer before the run finishes closing.
    answered = !isempty(history) && isanswer(history[end])
    if session.id != chat && webisrunning(session.status) && !answered
        push!(items, webstream(session, chat, turn))
    end
    visiblethread(thread) = !isempty(thread.events) || webisrunning(thread.status)
    for thread in Iterators.filter(visiblethread, source.threads)
        entries = webtimeline(thread, named, chat, grouped)
        body = [Base.HTML(entry.html) for entry in entries if entry.turn == thread.id]
        branch = webdetails("thread-$(thread.id)", workername(thread.id), body, thread.status)
        content = html(@htl("<div class='tool-message thread'>$branch</div>"))
        push!(items, (; id="message-thread-$(thread.id)", html=content, turn=session.id))
        append!(items, (entry for entry in entries if entry.turn != thread.id))
    end
    items
end

function webstream(id, prefix, tail, hidden)
    @htl("<article id=$id class='message assistant content-body' aria-label='Assistant response' hidden=$hidden><div class='content-body' data-stream-prefix>$prefix</div><span data-stream-tail>$tail</span><span class='streaming-cursor' aria-label='Streaming'></span></article>")
end

function webstream(session, chat, turn::String)
    id = "message-stream-$(session.id)"
    prefix, tail = webstreambody(session.streaming, chat)
    (; id, html=html(webstream(id, prefix, tail, isempty(session.streaming))), turn)
end

webcomponentfilter(::Val, component) = true
webcomponentfilter(::Val{:Enabled}, component) = component.enabled
webcomponentfilter(::Val{:Disabled}, component) = !component.enabled

function webcomponent(component)
    required, title = if component.required
        @htl("<span class='required-label'>Required</span>"), component.reason
    else
        nothing, "$(component.enabled ? "Disable" : "Enable") $(component.name)"
    end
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

totals(usage) = NamedTuple{keys(EMPTYUSAGE)}(usage)
webusage(::Nothing) = ""
function webusage(usage)
    cached = usage.cached > 0 ? " · $(usage.cached) cached" : ""
    usage.input + usage.output > 0 ? "$(usage.input) in · $(usage.output) out$cached" : ""
end

webdisplay(session) = @something get(session, :display, nothing) WebScene()

function webviews(snapshot; componentquery="", componentfilter="All")
    index = something(findfirst(session -> session.id == snapshot.active, snapshot.sessions), 0)
    selected = get(() -> emptywebsession(snapshot.active), snapshot.sessions, index)
    title = webtitle(selected)
    subtitle = title == selected.id || startswith(selected.id, "session-") ? "" : selected.id
    modelname = get(snapshot.model, :login, false) ? "Sign in" : isempty(snapshot.model.id) ? "Choose model" : snapshot.model.id
    named = webdisplay(selected).panels
    grouped = get(snapshot, :grouped, activitygrouped(Symbol(DEFAULTS.terminal.activity_style)))
    timeline = webtimeline(selected, named, selected.id, grouped)
    for turn in get(selected, :turns, ())
        # Live projections already have the result. Archived tools stay folded
        # until the user asks to see one, without serializing historical payloads.
        deferred = haskey(turn, :files) && isnothing(turn.run)
        append!(timeline, webtimeline(turn, named, selected.id, grouped, deferred))
    end
    streaming = webstreamcontent(selected.streaming, selected.id)
    commands = webcommands(snapshot)
    patches = (
        "announcements" => selected.status == "Running" ? runlabel(selected.status, length(selected.pending)) : selected.status,
        "sessions" => [websession(session, selected.id) for session in snapshot.sessions],
        "component-list" => webcomponents(snapshot.components, componentquery, componentfilter), "component-filters" => webfilters(componentfilter),
        "session-title" => title, "session-id" => subtitle, "model-name" => modelname,
        "component-count" => length(snapshot.components), "session-count" => length(snapshot.sessions), "catalogue-total" => length(snapshot.components),
        "enabled-count" => "$(count(component -> component.enabled, snapshot.components)) enabled",
    )
    (; active=selected.id, running=webisrunning(selected.status), usage=webusage(get(selected, :usage, nothing)), totals=get(selected, :usage, nothing), title, model=snapshot.model, timeline, streaming, commands, targets=get(selected, :targets, ()), now_ms=time_ns() ÷ 10^6,
        screen=get(snapshot, :screen, false), assets=get(snapshot, :assets, false), interactions=get(snapshot, :interactions, ()), patches=Dict(id => html(content) for (id, content) in patches))
end

function webthemegroup(light, current)
    options = [@htl("<option value=$(theme.name) selected=$(theme == current)>$(themelabel(theme))</option>") for theme in themes(light)]
    @htl("<optgroup label=$(themegroup(light))>$options</optgroup>")
end

function webpage(remote=false; theme=DEFAULT_THEME, settings=WebSettings())
    replace(WEBASSETS["index.html"].content,
        "{{theme}}" => html(@htl("<html lang='en' data-theme=$(theme.name)>")),
        "{{color}}" => html(@htl("<meta name='theme-color' content=$(webcolor(theme, :bg))>")),
        "{{icon}}" => html(@htl("<link rel='icon' href=$(webfavicon(theme))>")),
        "{{body}}" => html(@htl("<body data-remote=$(remote ? "true" : nothing) data-heartbeat=$(settings.heartbeat_seconds)>")),
        "{{stream}}" => html(webstream("streaming", nothing, "", true)),
        "{{themes}}" => html((webthemegroup(false, theme), webthemegroup(true, theme))))
end
