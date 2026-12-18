using CodecZlib: GzipCompressor

@settings WebSettings web(enabled, port, standalone_port, device_seconds, invitation_seconds, guest_adjectives, guest_animals, heartbeat_seconds, caret_seconds, poll_seconds, replay_events, https_origin, proxy_port)

include("workspace.jl")
include("notebook.jl")
include("assets.jl")
include("voice.jl")
include("themes.jl")

webassetdata(content) = (; content, etag="\"$(bytes2hex(sha256(content)))\"")
const WEBMIMES = Dict(".css" => "text/css", ".js" => "text/javascript", ".svg" => "image/svg+xml", ".webmanifest" => "application/manifest+json", ".png" => "image/png", ".woff2" => "font/woff2", ".license" => "text/plain")
webbinary(name) = endswith(name, ".png") || endswith(name, ".woff2")
include_dependency(@__DIR__)
const WEBASSETS = merge(Dict(name => begin
    path = joinpath(@__DIR__, name)
    include_dependency(path)
    webassetdata(webbinary(name) ? read(path) : read(path, String))
end for name in readdir(@__DIR__) if endswith(name, ".html") || haskey(WEBMIMES, splitext(name)[2])), Dict("themes.css" => webassetdata(webthemesheet())))

include("views.jl")

webisrunning(status) = status ∈ ("Running", "Streaming", "Scheduled", "Queued", "Stopping")
emptywebsession(id) = (; id, chat=id, title=id, events=JSONEvent[], streaming="", status="Ready", run=nothing, pending=(), usage=merge(EMPTYUSAGE, (; cost=nothing)))
function webtitle(events, fallback)
    prompt = findfirst(event -> event.type == "UserMessage", events)
    first(split(prompt === nothing || isempty(strip(events[prompt].content)) ? fallback : events[prompt].content, '\n'; limit=2))
end

function webslot(views, view)
    id, events = jsonview(view.source)
    turns = [webslot(views, views[key]) for key in view.turns]
    (; id, chat=string(view.chat), title=webtitle(events, id), events, turns, view.status, run=string(view.run), view.pending, view.usage)
end

mutable struct WebFeed
    sequence::Int
    events::Vector{NamedTuple}
    active::Set{String}
    latest::Dict{String,Int}
end

WebFeed() = WebFeed(0, NamedTuple[], Set{String}(), Dict{String,Int}())
discarded(feed) = feed.sequence - length(feed.events)
replay(feed, offset) = @view feed.events[clamp(offset - discarded(feed), 0, length(feed.events)) + 1:end]

struct Web{F,E,S,C,U,T,P,I}
    submit::F
    events::E
    snapshot::S
    catalogue::C
    configure::U
    targeted::T
    service::P
    incidents::I
    feed::WebFeed
    projections::Dict{Symbol,NamedTuple}
    titles::Dict{String,String}
    notebook::Notebook
    settings::WebSettings
    logins::Lockable{Dict{Tuple{String,UUID},Login},ReentrantLock}
    condition::Threads.Condition
    instance::UUID
end

const WebInterface = Web
websnapshot() = (active="main", sessions=(), model=(id="", protocol=""), tools=())
webcatalogue() = (components=(), generation=0)

function Web(submit; events=nothing, snapshot=websnapshot, catalogue=webcatalogue, configure=nothing, targeted=nothing, service=Returns(nothing), on_incident=nothing, settings=WebSettings(), notebook=Notebook())
    fallback = (; voice=(open, session, client) -> open(), submit=(session, text) -> submit(text), snapshot=session -> snapshot(), asset=(session, id) -> nothing, exists=Returns(true), chat=identity)
    scoped = merge(fallback, something(targeted, (;)))
    Web(submit, events, snapshot, catalogue, configure, scoped, service, on_incident, WebFeed(), Dict{Symbol,NamedTuple}(), Dict{String,String}(), notebook, settings, Lockable(Dict{Tuple{String,UUID},Login}()), notebook.condition, uuid4())
end

# A delayed label can outlive the completion event in the replay window.
isprojection(interface, event) = haskey(event, :chat) && (event.session != event.chat || haskey(interface.targeted, :host))

function expire!(interface::Web, event)
    views, feed = interface.projections, interface.feed
    if isprojection(interface, event) && feed.latest[event.session] == discarded(feed)
        delete!(feed.latest, event.session)
        view = views[Symbol(event.session)]
        issettled(view) && release!(views, view)
    end
end

function webappend(interface, event, source=nothing)
    lock(interface.condition) do
        source === nothing || present!(interface.projections, source)
        feed = interface.feed
        event.kind == "started" && push!(feed.active, event.run)
        event.kind in ("finished", "failed") && delete!(feed.active, event.run)
        feed.sequence += 1
        push!(feed.events, event)
        isprojection(interface, event) && (feed.latest[event.session] = feed.sequence)
        if length(feed.events) > interface.settings.replay_events
            expire!(interface, popfirst!(feed.events))
        end
        notify(interface.condition; all=true)
    end
    event
end

webrecord(interface, notice::Notice) = webrecord(interface, notice, Val(notice.kind))
webrecord(interface, notice, ::Val{:workspace}) = webappend(interface, (; kind="workspace", session=string(notice.session)))
webrecord(interface, notice, ::Val{:controls}) = webappend(interface, (; kind="controls"))
webrecord(interface, notice, ::Val{:provider}) = webappend(interface, (; kind="provider"))
webrecord(interface, notice, ::Val{:navigate}) = webappend(interface, (; kind="navigate", client=notice.value, destination=string(notice.session)))
webrecord(interface, notice, ::Val{:theme}) = webappend(interface, (; kind="theme"))
webrecord(interface, notice, kind::Val) = webappend(interface, noticeview(notice, kind), notice)

function webobserve(interface, events::Channel)
    Threads.@spawn for notice in events
        webrecord(interface, notice)
    end
end

webobserve(interface, events::Nothing) = interface
function webtrack(interface, handle::RunHandle)
    interface.events === nothing && webobserve(interface, handle.events)
    string(handle.id)
end

function webtrack(interface, value)
    run = gensym(:command)
    webtrack(interface, value, run)
    string(run)
end

webtrack(interface, session::Session, run) = webrecord(interface, Notice(session.id, run, :snapshot, session))
webtrack(interface, value, run) = webappend(interface, (; run=string(run), kind="status", value=string(value)))

websubmission(interface, handle::RunHandle) = (; run=webtrack(interface, handle), session=string(interface.targeted.chat(handle.session)))
websubmission(interface, session::Session) = (; run=webtrack(interface, session), session=string(session.id))
websubmission(interface, value) = (; run=webtrack(interface, value))
function webaccepted(interface, value, session, request)
    result = websubmission(interface, value)
    anchor!(interface, session, request, result.run)
    webjson(202, result)
end
webheaders(mime, cache="no-store", extra...) = ["Content-Type" => mime, "Cache-Control" => cache, "X-Content-Type-Options" => "nosniff", extra...]
webjson(status, value) = HTTP.Response(status, webheaders("application/json"), JSON.json(value))
webmissing() = HTTP.Response(404)

function webasset(name, request; remote=false, sockets="ws: wss:", theme=DEFAULT_THEME, settings=WebSettings())
    if name in ("index", "index.html")
        headers = webheaders("text/html; charset=utf-8", "no-store",
            "Content-Security-Policy" => "default-src 'self'; connect-src 'self' $sockets; img-src 'self' data: blob:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
            "Permissions-Policy" => "microphone=(self)", "Referrer-Policy" => "no-referrer")
        HTTP.Response(200, headers, webpage(remote; theme, settings))
    elseif name == "worker.js"
        assets = sort!([key for key in keys(WEBASSETS) if key != name && haskey(WEBMIMES, splitext(key)[2])])
        version = bytes2hex(sha256(join(WEBASSETS[key].etag for key in sort!(collect(keys(WEBASSETS))))))
        script = replace(WEBASSETS[name].content, "{{version}}" => version, "/* manifest */ []" => JSON.json(["/"; "/" .* assets]))
        HTTP.Response(200, webheaders("text/javascript"), script)
    elseif haskey(WEBASSETS, name) && haskey(WEBMIMES, splitext(name)[2])
        (; content, etag) = WEBASSETS[name]
        mime = WEBMIMES[splitext(name)[2]]
        headers = webheaders(webbinary(name) ? mime : "$mime; charset=utf-8", "private, no-cache", "ETag" => etag)
        HTTP.header(request, "If-None-Match", "") == etag ? HTTP.Response(304, headers, "") : HTTP.Response(200, headers, content)
    else
        webmissing()
    end
end

respond(interface, ::Val, ::Val, request, path) = webmissing()
@nospecializeinfer respond(interface, ::Val{:GET}, @nospecialize(::Val), request, path) = length(path) <= 1 ? webasset(get(path, 1, "index"), request) : webmissing()
respond(interface, ::Val{:GET}, ::Union{Val{:index},Val{Symbol("index.html")}}, request, path) =
    length(path) <= 1 ? webasset(get(path, 1, "index"), request; theme=webtheme(interface), interface.settings) : webmissing()
respond(interface, ::Val{:GET}, ::Val{:components}, request, path) = webjson(200, interface.catalogue())

websessionid(request) = HTTP.unescapeuri(HTTP.header(request, "X-JuliaForever-Session", ""))

respond(interface, ::Val{:GET}, ::Val{:state}, request, path) = webjson(200, websnapshot(interface, websessionid(request)))

# A new turn extends its chat in place; the renderer must see only the captured turns.
function webprojections(views)
    projections = copy(views)
    for (id, view) in views
        id === view.chat && (projections[id] = merge(view, (; turns=copy(view.turns))))
    end
    projections
end

function websnapshot(interface, selected="", revision=nothing, offset=0)
    render = !isnothing(revision)
    # The lazy conversations, edits and projections must share a cursor.
    snapshot, active, projections, titles, cursor, page = lock(interface.condition) do
        source = if render && haskey(interface.targeted, :render)
            interface.targeted.render(isempty(selected) ? nothing : Symbol(selected))
        else
            isempty(selected) ? interface.snapshot() : interface.targeted.snapshot(Symbol(selected))
        end
        id = isempty(selected) ? source.active : selected
        edits = if render
            signals = [event for event in replay(interface.feed, offset) if event.kind in ("status", "navigate")]
            (; pagechanges(interface, id, revision)..., signals)
        else
            (;)
        end
        source, id, webprojections(interface.projections), copy(interface.titles), interface.feed.sequence, edits
    end
    sources = Dict{String,NamedTuple}(session.id => session for session in snapshot.sessions)
    for (id, view) in projections
        id === view.chat && get!(() -> webslot(projections, view), sources, string(id))
    end
    sessions = sort!(collect(values(sources)); by=session -> session.id)
    map!(sessions, sessions) do session
        if render && session.id != active && haskey(titles, session.id)
            merge(session, (; title=titles[session.id]))
        else
            webmergeprojection(projections, session, render)
        end
    end
    haskey(sources, active) || (active = isempty(sessions) ? snapshot.active : first(sessions).id)
    lock(interface.condition) do
        for session in sessions
            session.title != session.id && (interface.titles[session.id] = session.title)
        end
    end
    merge(snapshot, interface.catalogue(), (; active, sessions, cursor), page)
end

function webmergeprojection(projections, session, render)
    view = get(projections, Symbol(session.id), nothing)
    turns = map(turn -> webmergeprojection(projections, turn, render), get(session, :turns, ()))
    threads = map(child -> webmergeprojection(projections, child, render), get(session, :threads, ()))
    title = webtitle(session.events, isempty(turns) ? get(session, :title, session.id) : first(turns).title)
    live = view !== nothing && string(view.run) == session.run && webisrunning(session.status)
    streaming = live ? view.streaming : ""
    status = live && view.status == "Complete" && all(id -> string(id) == session.run, session.pending) ? "Complete" : session.status
    activity = render && view !== nothing && SessionEvents(view.source) === session.events ? (; activity=view) : (;)
    merge(session, (; turns, threads, title, streaming, status, activity...))
end

function respond(interface, ::Val{:POST}, ::Val{:markdown}, request, path)
    webjson(200, (; html=html(webmarkdown(String(request.body)))))
end

function respond(interface, ::Val{:POST}, ::Val{:runs}, request, path)
    id = websessionid(request)
    if HTTP.hasheader(request, "Content-Type", "application/json")
        passage = JSON.parse(String(request.body), Passage)
        inscribe!(interface, id, passage.edits) do _
            value = invokelatest(interface.targeted.submit, Symbol(id), passage.text)
            webaccepted(interface, value, id, request)
        end
    else
        payload = submission(request, assetsource(interface.service(:assets)))
        value = isempty(id) ? invokelatest(interface.submit, payload) : invokelatest(interface.targeted.submit, Symbol(id), payload)
        webaccepted(interface, value, id, request)
    end
end

function respond(interface, ::Val{:GET}, ::Val{:runs}, request, path)
    id = HTTP.unescapeuri(path[2])
    run = lock(interface.condition) do
        feed = interface.feed
        events = [event for event in feed.events if get(event, :run, nothing) == id]
        dropped = discarded(feed)
        done = id ∉ feed.active && (!isempty(events) || dropped > 0)
        (; events, done, dropped)
    end
    webjson(200, run)
end

function respond(interface, ::Val{:POST}, ::Val{:components}, request, path)
    name = HTTP.unescapeuri(path[2])
    entries = Dict(entry.id => entry for entry in interface.catalogue().components if !entry.required)
    entry = entries[name]
    enabled = JSON.parse(String(request.body))["enabled"]::Bool
    interface.configure(Symbol(entry.id), enabled)
    result = interface.catalogue()
    webappend(interface, (; kind="components", value=result))
    webjson(200, result)
end

function webwait(interface, offset, waiting)
    if waiting && offset == interface.feed.sequence
        timer = Timer(_ -> lock(() -> notify(interface.condition; all=true), interface.condition), interface.settings.poll_seconds)
        try wait(interface.condition) finally close(timer) end
    end
end

function webbatch(f, interface, offset::Int, waiting, session="", revision=0, presence=nothing)
    lock(interface.condition) do
        changed = changed!(interface.notebook, session, revision, presence)
        webwait(interface, offset, waiting && !changed)
        feed = interface.feed
        f(feed.sequence, replay(feed, offset), max(0, discarded(feed) - offset))
    end
end

function respond(interface, ::Val{:GET}, ::Val{:events}, request, path)
    batch = webbatch(interface, parse(Int, get(path, 2, "0")), occursin("wait=true", request.target)) do next, events, dropped
        (; next, events=copy(events), dropped)
    end
    webjson(200, batch)
end

function respond(interface, ::Val{:GET}, route::Union{Val{:view},Val{:notebook}}, request, path)
    selected = websessionid(request)
    query = HTTP.URIs.queryparams(HTTP.URI(request.target))
    instance = HTTP.header(request, "X-JF-Instance", "")
    current = isempty(instance) || instance == string(interface.instance)
    offset = current && length(path) > 1 ? parse(Int, path[2]) : lock(() -> interface.feed.sequence, interface.condition)
    revision = current ? parse(Int, get(query, "revision", "0")) : 0
    waiting = current && get(query, "wait", "false") == "true"
    presence = haskey(query, "presence") ? parse(Int, query["presence"]) : nothing
    book = (route === Val(:notebook) || haskey(query, "notebook")) && haskey(interface.targeted, :host)
    started, cursor, changes = webbatch(interface, offset, waiting, selected, revision, presence) do cursor, events, dropped
        started = time_ns()
        incremental = waiting && !book && !isempty(selected) && iszero(dropped) && offset <= cursor
        started, cursor, incremental ? webchanges(interface, selected, events, revision, haskey(query, "turns")) : nothing
    end
    view = if book
        fetch(Threads.@spawn notebook(interface, selected))
    elseif isnothing(changes)
        webfullview(interface, selected, query, offset, revision)
    else
        changes(selected, cursor)
    end
    if !isnothing(presence)
        peers = cursors!(interface.notebook, view.active, waiting, presence)
        view = merge(view, peers)
    end
    response = if !waiting && HTTP.headercontains(request, "Accept-Encoding", "gzip")
        headers = webheaders("application/json", "no-store", "Content-Encoding" => "gzip")
        HTTP.Response(200, headers, Base.transcode(GzipCompressor, JSON.json(view)))
    else
        webjson(200, view)
    end
    waiting && observeweb!(interface.incidents, :view, response, time_ns() - started)
    response
end

function webchanges(interface, selected, events, revision, turns)
    if all(event -> event.kind in ("delta", "account"), events)
        text = [event for event in events if event.kind == "delta" && event.chat == selected && event.value.kind == "text"]
        ids = unique!(String[event.session for event in text])
        projections = interface.projections
        drafts = Dict(id => draft for id in ids for draft in (projections[Symbol(id)].streaming,) if richstream(draft))
        page = pagechanges(interface, selected, revision)
        (id, cursor) -> webdeltaview(id, cursor, text, drafts, page)
    elseif turns && haskey(interface.targeted, :host) && all(event -> isturn(event, selected), events)
        turnchanges(interface, selected, events, revision)
    end
end

isturn(event, chat) = event.kind in ("started", "account", "delta", "commit", "usage", "tool_label", "finished", "failed", "compaction") && event.chat == chat && event.session != chat

function webfullview(interface, selected, query, offset, revision)
    frame = Threads.@spawn begin
        snapshot = websnapshot(interface, selected, revision, offset)
        view = webviews(snapshot; componentquery=get(query, "components", ""), componentfilter=get(query, "filter", "All"))
        controls = webcontrols(interface, snapshot.signals)
        merge(view, controls, (; instance=string(interface.instance), snapshot.cursor, snapshot.revision, snapshot.edits, theme=webtheme(interface).name, notices=[event.value for event in snapshot.signals if event.kind == "status"]))
    end
    fetch(frame)
end

function webdeltaview(selected, cursor, events, drafts, page)
    rich = Dict(id => webstreamcontent(text, selected) for (id, text) in drafts)
    plain = filter(event -> !haskey(rich, event.session), events)
    delta = join(event.value.text for event in plain if event.session == selected)
    deltas = [(; id=event.session, event.value.text) for event in plain if event.session != selected]
    visuals = [(; id=id == selected ? "" : id, draft...) for (id, draft) in rich]
    (; active=selected, cursor, delta, deltas, visuals, page...)
end

function webauthorized(request::HTTP.Request, loopback::Bool; upgrade=false)
    origin = HTTP.header(request, "Origin", "")
    authority = HTTP.header(request, "Host", "")

    localhost = occursin(r"^(127\.0\.0\.1|localhost|\[::1\])(:[0-9]{1,5})?$"i, authority)
    sameorigin = origin in ("http://$authority", "https://$authority")
    (!loopback || localhost) && (sameorigin || (!upgrade && (request.method != "POST" || isempty(origin))))
end

webpath(request) = first(eachsplit(request.target, '?'; limit=2))
webarea(route) = route in (:index, :state, :view, :events, :runs, :components) ? route : :request

function respond(interface, request; loopback=false)
    webauthorized(request, loopback) ? webroute(interface, request) : HTTP.Response(403)
end

function webroute(interface, request)
    path = split(webpath(request), '/'; keepempty=false)
    name = get(path, 1, "index")
    static = request.method == "GET" && length(path) == 1 && haskey(WEBASSETS, name) && name != "index.html"
    route = static ? :request : Symbol(name)
    area = webarea(route)
    waiting = startswith(request.target, "/login/wait/") || area in (:events, :view) && occursin("wait=true", request.target)
    started = time_ns()
    response = ScopedValues.with(WEB_CLIENT => webclient(HTTP.header(request, "X-JF-Client", ""))) do
        static ? webasset(name, request) : respond(interface, Val(Symbol(request.method)), Val(route), request, path)
    end
    waiting || observeweb!(interface.incidents, area, response, time_ns() - started)
    response
end

observeweb!(::Nothing, area, response, duration) = nothing
function observeweb!(sink, area, response, duration)
    200 <= response.status < 400 && duration > repairoptions(sink).web_response_ms * 10^6 && report!(sink, :web, area, duration)
    nothing
end

function webupgrade(interface, stream, loopback, access)
    request = stream.message
    uri = HTTP.URI(request.target)
    launcher = interface.service(:live_voice)
    authorized = webauthorized(request, loopback; upgrade=true)
    session = Symbol(get(HTTP.URIs.queryparams(uri), "session", ""))
    if !authorized || uri.path != "/live-voice" || !(launcher isa SessionLauncher) || !interface.targeted.exists(session)
        HTTP.setstatus(stream, authorized ? 404 : 403)
        HTTP.startwrite(stream)
    else
        client = webclient(get(HTTP.URIs.queryparams(uri), "client", ""))
        WS.upgrade(stream; maxframesize=128 * 1024) do socket
            timer = access === nothing ? nothing : Timer(_ -> webauthorized(access, request) || close(socket), 1; interval=1)
            try
                interface.targeted.voice(session, client) do
                    webvoice(socket, launcher)
                end
            finally
                timer === nothing || close(timer)
            end
        end
    end
    stream
end

include("access.jl")

webgate(interface, ::Nothing, handler) = handler

function weblisten(interface, host, port; access=nothing, max_body_bytes=nothing, options...)
    loopback = access === nothing && host in ("127.0.0.1", "localhost", "::1")
    handle = function (request)
        if access === nothing
            respond(interface, request; loopback)
        else
            device = webdevice(access, request)
            response = if device isa Guest
                ScopedValues.with(WEB_GUEST => true) do
                    respond(interface, request; loopback)
                end
            elseif device isa Device
                respond(interface, request; loopback)
            else
                webunauthorized()
            end
            device !== nothing && webdevice(access, request) == device ? expiring(response, device) : webunauthorized()
        end
    end
    buffered = max_body_bytes === nothing ? HTTP.streamhandler(handle) : HTTP.streamhandler(handle; max_body_bytes)
    handler = stream -> WS.isupgrade(stream.message) ? webupgrade(interface, stream, loopback, access) : buffered(stream)
    HTTP.listen!(webgate(interface, access, handler), host, port; invokelatest=true, options...)
end

struct PublishedWeb{S,O,T}
    server::S
    origin::O
    tunnel::T
    access::WebAccess
end

Base.wait(web::PublishedWeb) = wait(web.server)
HTTP.port(web::PublishedWeb) = HTTP.port(web.server)
weblink(web::PublishedWeb) = weblink(web.access)
weblink(web) = nothing
issue!(web::PublishedWeb) = issue!(web.access)
issue!(web) = web

stopweb(web) = (close(web); web)
stopweb(web::HTTP.Server) = (HTTP.forceclose(web); web)

function Base.close(web::PublishedWeb)
    try
        close(web.tunnel)
    finally
        try
            HTTP.forceclose(web.origin)
        finally
            HTTP.forceclose(web.server)
        end
    end
    web
end

weburl(server, host="127.0.0.1") = "http://$(host == "::1" ? "[::1]" : host):$(HTTP.port(server))"

webpublish(interface, server, ::Nothing, announce; options...) = server
function webpublish(interface, server, publish, announce; options...)
    access = interface.service(:access)
    access === nothing && (access = WebAccess())
    port = publish isa WebProxy ? publish.port : 0
    origin = weblisten(interface, "127.0.0.1", port; access, options...)
    function update(verify, url, status)
        publish!(verify, access, url)
        webappend(interface, (; kind="controls"))
        announce(Val(:remote), WebPublication(weblink(access), status))
    end
    update(url, status) = update(!isempty, url, status)
    update(status) = update("", status)
    tunnel = publish(weburl(origin), update)
    PublishedWeb(server, origin, tunnel, access)
end

function serveweb(submit; host="127.0.0.1", port=DEFAULTS.web.standalone_port, events=nothing, snapshot=websnapshot, catalogue=webcatalogue, configure=nothing, targeted=nothing, service=Returns(nothing), on_incident=nothing, settings=WebSettings(), notebook=Notebook(), publisher=nothing, announce=(kind, link) -> link, options...)
    interface = Web(submit; events, snapshot, catalogue, configure, targeted, service, on_incident, settings, notebook)
    server = weblisten(interface, host, port; options...)
    webobserve(interface, events)
    announce(Val(:local), WebLink(weburl(server, host)))
    webpublish(interface, server, publisher, announce; options...)
end

component(::Type{Web}, options) = serveweb
dependencies(::Type{Web}) = (:commands, :notebook)
componentcategory(::Type{Web}) = "Interfaces"
