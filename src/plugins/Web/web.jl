include("workspace.jl")
include("assets.jl")
include("voice.jl")
include("themes.jl")

webassetdata(content) = (; content, etag="\"$(bytes2hex(sha256(content)))\"")
const WEBMIMES = Dict(".css" => "text/css", ".js" => "text/javascript", ".svg" => "image/svg+xml", ".webmanifest" => "application/manifest+json", ".png" => "image/png")
include_dependency(@__DIR__)
const WEBASSETS = merge(Dict(name => begin
    path = joinpath(@__DIR__, name)
    include_dependency(path)
    webassetdata(endswith(name, ".png") ? read(path) : read(path, String))
end for name in readdir(@__DIR__) if name == "views.jl" || endswith(name, ".html") || haskey(WEBMIMES, splitext(name)[2])), Dict("themes.css" => webassetdata(webthemesheet())))
const WEBVIEWS = Lockable(Ref(false))

function loadwebviews!()
    lock(WEBVIEWS) do loaded
        loaded[] || Base.include_string(@__MODULE__, WEBASSETS["views.jl"].content, joinpath(@__DIR__, "views.jl"))
        loaded[] = true
    end
end

webdraft() = (; streaming=IOBuffer(), visual=false, marker="")
emptywebsession(id) = (; id, chat=id, title=id, events=JSONEvent[], webdraft()..., status="Ready", run=nothing, pending=(), usage=merge(EMPTYUSAGE, (; cost=nothing)))
function webtitle(events, fallback)
    prompt = findfirst(event -> event.type == "UserMessage", events)
    first(split(prompt === nothing || isempty(strip(events[prompt].content)) ? fallback : events[prompt].content, '\n'; limit=2))
end
webprojection(previous, ::Val, event) = previous
webprojection(previous, ::Val{:started}, event) = merge(previous, (; status="Running", run=something(previous.run, event.run), pending=Tuple(union(previous.pending, (event.run,)))))
webprojection(previous, ::Val{:snapshot}, event) = merge(previous, (; events=event.value.events))
webprojection(previous, ::Val{:commit}, event) = merge(previous, webdraft(), (; events=event.value.events, status="Running", run=event.run))
function webprojection(previous, kind::Union{Val{:finished},Val{:failed}}, event)
    status = kind isa Val{:finished} ? "Complete" : "Failed"
    fields = kind isa Val{:finished} ? (; events=event.value.events) : (;)
    finishprojection(previous, event.run, status, "Queued", (; run=event.run, webdraft()..., fields...))
end
webprojection(previous, ::Val{:usage}, event) = merge(previous, (; usage=event.value))
webprojection(previous, ::Val{:delta}, event) = webdelta(previous, Val(Symbol(event.value.kind)), event)
webdelta(previous, ::Val, event) = previous
function webdelta(previous, ::Val{:text}, event)
    text = event.value.text
    write(previous.streaming, text)
    scanned = previous.visual ? "" : previous.marker * text
    visual = previous.visual || hasvisual(scanned)
    marker = visual ? "" : String(last(scanned, length(VISUAL_FENCE) - 1))
    merge(previous, (; status="Streaming", run=event.run, visual, marker))
end

struct Web{F,E,S,C,U,T,P,I}
    submit::F
    events::E
    snapshot::S
    catalogue::C
    configure::U
    targeted::T
    service::P
    incidents::I
    runs::Lockable{Dict{String,NamedTuple},ReentrantLock}
    feed::Vector{NamedTuple}
    projections::Dict{String,NamedTuple}
    condition::Threads.Condition
    instance::UUID
end

const WebInterface = Web
websnapshot() = (active="main", sessions=(), model=(id="", protocol=""), tools=())
webcatalogue() = (components=(), generation=0)
webunconfigured(name, enabled) = throw(ArgumentError("Component mergesettings is unavailable."))

function Web(submit; events=nothing, snapshot=websnapshot, catalogue=webcatalogue, configure=webunconfigured, targeted=nothing, service=Returns(nothing), on_incident=nothing)
    fallback = (; voice=(open, session, client) -> open(), submit=(session, text) -> submit(text), snapshot=session -> snapshot(), asset=(session, id) -> nothing, exists=Returns(true), chat=identity)
    scoped = merge(fallback, something(targeted, (;)))
    Web(submit, events, snapshot, catalogue, configure, scoped, service, on_incident, Lockable(Dict{String,NamedTuple}()), NamedTuple[], Dict{String,NamedTuple}(), Threads.Condition(), uuid4())
end

function webappend(interface, event)
    lock(interface.condition) do
        push!(interface.feed, event)
        webproject!(interface.projections, event, Val(haskey(event, :session)))
        notify(interface.condition; all=true)
    end
    event
end

webproject!(projections, event, ::Val{false}) = projections
function webproject!(projections, event, ::Val{true})
    previous = get(() -> emptywebsession(event.session), projections, event.session)
    projections[event.session] = merge(webprojection(previous, Val(Symbol(event.kind)), event), (; chat=get(event, :chat, previous.chat)))
end

emptywebrun() = (; events=NamedTuple[], done=false)
webnotice(notice, ::Val) = noticeview(notice)
webnotice(notice, ::Val{:usage}) = (; session=string(notice.session), chat=string(notice.chat), run=string(notice.run), kind="usage", value=notice.value)

webrecord(interface, notice::Notice) = webrecord(interface, notice, Val(notice.kind))
webrecord(interface, notice, ::Val{:workspace}) = webappend(interface, (; kind="workspace", session=string(notice.session)))
webrecord(interface, notice, ::Val{:controls}) = webappend(interface, (; kind="controls"))
webrecord(interface, notice, ::Val{:navigate}) = webappend(interface, (; kind="navigate", client=notice.value, destination=string(notice.session)))
webrecord(interface, notice, ::Val{:theme}) = webappend(interface, (; kind="theme"))

function webrecord(interface, notice, ::Val)
    id, event = string(notice.run), webnotice(notice, Val(notice.kind))
    if notice.kind === :started
        lock(interface.condition) do
            get!(() -> merge(emptywebsession(event.session), (; events=jsonview(notice.value.initial).events)), interface.projections, event.session)
        end
    end
    lock(interface.runs) do runs
        previous = get!(emptywebrun, runs, id)
        push!(previous.events, event)
        runs[id] = (; previous.events, done=previous.done || notice.kind in (:finished, :failed))
    end
    webappend(interface, event)
end

function webobserve(interface, events::Channel)
    Threads.@spawn for notice in events
        try
            webrecord(interface, notice)
        catch error
            report!(interface.incidents, :web, :projection, error, catch_backtrace())
            rethrow()
        end
    end
end

webobserve(interface, events::Nothing) = interface
function webtrack(interface, handle::RunHandle)
    id = string(handle.id)
    lock(runs -> get!(emptywebrun, runs, id), interface.runs)
    interface.events === nothing && webobserve(interface, handle.events)
    id
end
webvalue(session::Session) = (; session=string(session.id), kind="snapshot", value=jsonview(session))
webvalue(value) = (; kind="status", value=string(value))

function webtrack(interface, value)
    id = string(gensym(:command))
    event = merge((; run=id), webvalue(value))
    lock(interface.runs) do runs
        runs[id] = (; events=[event], done=true)
    end
    webappend(interface, event)
    id
end

websubmission(interface, handle::RunHandle) = (; run=webtrack(interface, handle), session=string(interface.targeted.chat(handle.session)))
websubmission(interface, session::Session) = (; run=webtrack(interface, session), session=string(session.id))
websubmission(interface, value) = (; run=webtrack(interface, value))
webaccepted(interface, value) = webjson(202, websubmission(interface, value))
webaccepted(interface, invalid::InvalidCommand) = failure(400, invalid.message)
webheaders(mime, cache="no-store", extra...) = ["Content-Type" => mime, "Cache-Control" => cache, "X-Content-Type-Options" => "nosniff", extra...]
webjson(status, value) = HTTP.Response(status, webheaders("application/json"), JSON.json(value))
failure(status, message) = webjson(status, (; error=message))
webmissing() = failure(404, "Not found.")

function webasset(name, request; remote=false, sockets="ws: wss:", theme=first(ALL_THEMES))
    if name in ("index", "index.html")
        headers = webheaders("text/html; charset=utf-8", "no-store",
            "Content-Security-Policy" => "default-src 'self'; connect-src 'self' $sockets; img-src 'self' data: blob:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
            "Permissions-Policy" => "microphone=(self)", "Referrer-Policy" => "no-referrer")
        HTTP.Response(200, headers, invokelatest(webpage, remote; theme))
    elseif name == "worker.js"
        assets = sort!([key for key in keys(WEBASSETS) if key != name && haskey(WEBMIMES, splitext(key)[2])])
        version = bytes2hex(sha256(join(WEBASSETS[key].etag for key in sort!(collect(keys(WEBASSETS))))))
        script = replace(WEBASSETS[name].content, "{{version}}" => version, "/* manifest */ []" => JSON.json(["/"; "/" .* assets]))
        HTTP.Response(200, webheaders("text/javascript"), script)
    elseif haskey(WEBASSETS, name) && haskey(WEBMIMES, splitext(name)[2])
        (; content, etag) = WEBASSETS[name]
        mime = WEBMIMES[splitext(name)[2]]
        headers = webheaders(endswith(name, ".png") ? mime : "$mime; charset=utf-8", "private, no-cache", "ETag" => etag)
        HTTP.header(request, "If-None-Match", "") == etag ? HTTP.Response(304, headers, "") : HTTP.Response(200, headers, content)
    else
        webmissing()
    end
end

respond(interface, ::Val, ::Val, request, path) = webmissing()
respond(interface, ::Val{:GET}, ::Val, request, path) = length(path) <= 1 ? webasset(get(path, 1, "index"), request) : webmissing()
respond(interface, ::Val{:GET}, ::Union{Val{:index},Val{Symbol("index.html")}}, request, path) =
    length(path) <= 1 ? webasset(get(path, 1, "index"), request; theme=webtheme(interface)) : webmissing()
respond(interface, ::Val{:GET}, ::Val{:components}, request, path) = webjson(200, interface.catalogue())

websessionid(request) = HTTP.unescapeuri(HTTP.header(request, "X-JuliaForever-Session", ""))

respond(interface, ::Val{:GET}, ::Val{:state}, request, path) = webjson(200, websnapshot(interface, websessionid(request)))

function websnapshot(interface, selected="")
    lock(interface.condition) do
        snapshot = isempty(selected) ? interface.snapshot() : interface.targeted.snapshot(Symbol(selected))
        sources = Dict{String,NamedTuple}(id => projected for (id, projected) in interface.projections if id == projected.chat)
        foreach(session -> sources[session.id] = session, snapshot.sessions)
        sessions = map(session -> webmergeprojection(interface, session), sort!(collect(values(sources)); by=session -> session.id))
        active = isempty(selected) ? snapshot.active : selected
        haskey(sources, active) || (active = isempty(sessions) ? snapshot.active : first(sessions).id)
        merge(snapshot, interface.catalogue(), (; active, sessions, cursor=length(interface.feed)))
    end
end

function webmergeprojection(interface, session)
    projected = get(() -> emptywebsession(session.id), interface.projections, session.id)
    turns = map(turn -> webmergeprojection(interface, turn), get(session, :turns, ()))
    fallback = isempty(turns) ? get(session, :title, session.id) : first(turns).title
    merge(session, (; turns, title=webtitle(session.events, fallback), streaming=webstreaming(projected, session), status=webstatus(projected, session)))
end

function webtext(projected)
    seekstart(projected.streaming)
    text = read(projected.streaming, String)
    seekend(projected.streaming)
    text
end

webstreaming(projected, session) = session.status ∈ ("Running", "Streaming", "Stopping") && projected.run == session.run ? webtext(projected) : ""
function webstatus(projected, session)
    if projected.run == session.run && projected.status ∈ ("Complete", "Queued")
        pending = get(session, :pending, get(projected, :pending, ()))
        finished = all(isequal(projected.run), pending)
        cancelled = session.status ∈ ("Stopping", "Stopped")
        finished ? (cancelled ? "Stopped" : "Complete") : (cancelled ? "Stopping" : "Queued")
    else
        session.status
    end
end

function respond(interface, ::Val{:POST}, ::Val{:runs}, request, path)
    id = websessionid(request)
    selected = isempty(id) ? nothing : Symbol(id)
    available = selected === nothing || interface.targeted.exists(selected)
    payload = available ? submission(request, assetsource(interface.service(:assets))) : nothing
    if !available
        failure(400, "Choose an existing session.")
    elseif payload === nothing || (payload isa AbstractString && isempty(strip(payload)))
        failure(400, "Enter a message or attach a file.")
    else
        value = selected === nothing ? invokelatest(interface.submit, payload) : invokelatest(interface.targeted.submit, selected, payload)
        webaccepted(interface, value)
    end
end

function respond(interface, ::Val{:GET}, ::Val{:runs}, request, path)
    if length(path) == 2
        lock(interface.runs) do runs
            id = HTTP.unescapeuri(path[2])
            haskey(runs, id) ? webjson(200, runs[id]) : webmissing()
        end
    else
        webmissing()
    end
end

function respond(interface, ::Val{:POST}, ::Val{:components}, request, path)
    name = HTTP.unescapeuri(get(path, 2, ""))
    entries = Dict(entry.id => entry for entry in interface.catalogue().components)
    length(path) == 2 && haskey(entries, name) ? webconfigure(interface, entries[name], JSON.parse(String(request.body))) : webmissing()
end

function webconfigure(interface, entry, payload)
    if !(payload isa AbstractDict && get(payload, "enabled", nothing) isa Bool)
        failure(400, "Expected an enabled boolean.")
    elseif entry.required && !payload["enabled"]
        failure(409, entry.reason)
    else
        interface.configure(Symbol(entry.id), payload["enabled"])
        result = interface.catalogue()
        webappend(interface, (; kind="components", value=result))
        webjson(200, result)
    end
end

function webwait(interface, offset, waiting)
    isvalid = 0 <= offset <= length(interface.feed)
    if isvalid && waiting && offset == length(interface.feed)
        timer = Timer(_ -> lock(() -> notify(interface.condition; all=true), interface.condition), 25)
        try wait(interface.condition) finally close(timer) end
    end
    isvalid
end

webbatch(interface, ::Nothing, waiting) = failure(400, "Invalid event cursor.")
function webbatch(interface, offset::Int, waiting)
    lock(interface.condition) do
        webwait(interface, offset, waiting) ? (; cursor=length(interface.feed), events=interface.feed[offset + 1:end]) : webbatch(interface, nothing, waiting)
    end
end

function respond(interface, ::Val{:GET}, ::Val{:events}, request, path)
    batch = webbatch(interface, tryparse(Int, get(path, 2, "0")), occursin("wait=true", request.target))
    batch isa HTTP.Response ? batch : webjson(200, (; next=batch.cursor, batch.events))
end

function respond(interface, ::Val{:GET}, ::Val{:view}, request, path)
    selected = websessionid(request)
    loadwebviews!()
    query = HTTP.URIs.queryparams(HTTP.URI(request.target))
    offset = tryparse(Int, get(path, 2, string(lock(() -> length(interface.feed), interface.condition))))
    waiting = get(query, "wait", "false") == "true"
    instance = HTTP.header(request, "X-JF-Instance", "")
    isempty(instance) || instance == string(interface.instance) || return failure(409, "Server restarted.")
    batch = webbatch(interface, offset, waiting)
    started = time_ns()
    response = webviewresponse(interface, batch, selected, query, offset, waiting)
    waiting && observeweb!(interface.incidents, :view, response, time_ns() - started)
    response
end

webviewresponse(interface, batch::HTTP.Response, selected, query, offset, waiting) = batch
function webviewresponse(interface, batch, selected, query, offset, waiting)
    if waiting && !isempty(selected) && all(event -> event.kind in ("delta", "account"), batch.events)
        text = [event for event in batch.events if event.kind == "delta" && event.chat == selected && event.value.kind == "text"]
        drafts = lock(interface.condition) do
            batch.cursor == length(interface.feed) ?
                Dict(id => webtext(interface.projections[id]) for id in unique(event.session for event in text) if interface.projections[id].visual) : nothing
        end
        drafts === nothing || return webdeltaview(interface, selected, batch.cursor, text, drafts)
    end
    snapshot = websnapshot(interface, selected)
    view = invokelatest(webviews, snapshot; sessionquery=get(query, "sessions", ""), componentquery=get(query, "components", ""), componentfilter=get(query, "filter", "All"), commandquery=get(query, "commands", ""), asset=interface.targeted.asset)
    controls = webcontrols(interface, snapshot.active, offset, snapshot.cursor)
    webjson(200, merge(view, controls, (; instance=string(interface.instance), snapshot.cursor, theme=webtheme(interface).name, notices=webnotices(interface, offset, snapshot.cursor))))
end

function webdeltaview(interface, selected, cursor, events, drafts)
    rich = Dict(id => invokelatest(webstreamcontent, text, selected, interface.targeted.asset) for (id, text) in drafts)
    plain = filter(event -> !haskey(rich, event.session), events)
    delta = join(event.value.text for event in plain if event.session == selected)
    deltas = [(; id=event.session, event.value.text) for event in plain if event.session != selected]
    visuals = [(; id=id == selected ? "" : id, draft...) for (id, draft) in rich]
    webjson(200, (; active=selected, cursor, delta, deltas, visuals))
end

function webnotices(interface, offset, cursor)
    lock(interface.condition) do
        [event.value for event in @view(interface.feed[offset + 1:cursor]) if event.kind == "status"]
    end
end

function webdenial(request, loopback; upgrade=false)
    origin = HTTP.header(request, "Origin", "")
    authority = HTTP.header(request, "Host", "")

    localhost = occursin(r"^(127\.0\.0\.1|localhost|\[::1\])(:[0-9]{1,5})?$"i, authority)
    sameorigin = origin in ("http://$authority", "https://$authority")
    if loopback && !localhost
        (failure(403, "A loopback Host is required."),)
    elseif !sameorigin && (upgrade || (request.method == "POST" && !isempty(origin)))
        (failure(403, "A same-origin request is required."),)
    else
        ()
    end
end

webpath(request) = first(eachsplit(request.target, '?'; limit=2))

function respond(interface, request; loopback=false)
    denied = webdenial(request, loopback)
    isempty(denied) || return only(denied)
    path = split(webpath(request), '/'; keepempty=false)
    route = Symbol(get(path, 1, "index"))
    area = route in (:index, :state, :view, :events, :runs, :components) ? route : :request
    waiting = area in (:events, :view) && occursin("wait=true", request.target)
    started = time_ns()
    response = webcatch(interface.incidents, area) do
        ScopedValues.with(WEB_CLIENT => webclient(HTTP.header(request, "X-JF-Client", ""))) do
            respond(interface, Val(Symbol(request.method)), Val(route), request, path)
        end
    end
    waiting || observeweb!(interface.incidents, area, response, time_ns() - started)
    response
end

observeweb!(::Nothing, area, response, duration) = nothing
function observeweb!(sink, area, response, duration)
    200 <= response.status < 400 && duration > repairoptions(sink).web_response_ms * 10^6 && report!(sink, :web, area, duration)
    nothing
end

const InvalidWebRequest = Union{ArgumentError,KeyError,BoundsError,JSON.ParseError}
function webcatch(operation, sink, area)
    try
        operation()
    catch error
        error isa InvalidWebRequest || report!(sink, :web, area, error, catch_backtrace())
        webrequesterror(error)
    end
end

webrequesterror(error::ArgumentError) = failure(400, error.msg)
webrequesterror(::Union{KeyError,BoundsError,JSON.ParseError}) = failure(400, "Invalid request.")
function webrequesterror(error)
    @error "Web request failed" exception=(error, catch_backtrace())
    failure(500, "The request failed.")
end

function webupgrade(interface, stream, loopback, access)
    request = stream.message
    uri = HTTP.URI(request.target)
    launcher = interface.service(:live_voice)
    denial = webdenial(request, loopback; upgrade=true)
    session = Symbol(get(HTTP.URIs.queryparams(uri), "session", ""))
    if !isempty(denial) || uri.path != "/live-voice" || !(launcher isa SessionLauncher) || !interface.targeted.exists(session)
        HTTP.setstatus(stream, isempty(denial) ? 404 : only(denial).status)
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

@kwdef struct WebSettings
    enabled::Bool = DEFAULTS.web.enabled
    port::Int = DEFAULTS.web.port
    standalone_port::Int = DEFAULTS.web.standalone_port
    device_seconds::Int = DEFAULTS.web.device_seconds
    invitation_seconds::Int = DEFAULTS.web.invitation_seconds
    https_origin::String = DEFAULTS.web.https_origin
    proxy_port::Int = DEFAULTS.web.proxy_port
end

webgate(interface, ::Nothing, handler) = handler

function weblisten(interface, host, port; access=nothing, max_body_bytes=nothing, options...)
    loopback = access === nothing && host in ("127.0.0.1", "localhost", "::1")
    handle = function (request)
        response = respond(interface, request; loopback)
        if access === nothing
            response
        else
            device = webdevice(access, request)
            device === nothing ? webunauthorized() : expiring(response, device)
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
    tunnel = try
        publish(weburl(origin), (url, status) -> begin
            publish!(access, url)
            announce(Val(:remote), WebPublication(weblink(access), status))
        end)
    catch
        HTTP.forceclose(origin)
        rethrow()
    end
    if tunnel isa Union{Nothing,WebPublication}
        HTTP.forceclose(origin)
        server
    else
        PublishedWeb(server, origin, tunnel, access)
    end
end

function serveweb(submit; host="127.0.0.1", port=DEFAULTS.web.standalone_port, events=nothing, snapshot=websnapshot, catalogue=webcatalogue, configure=webunconfigured, targeted=nothing, service=Returns(nothing), on_incident=nothing, publisher=nothing, announce=(kind, link) -> link, options...)
    loadwebviews!()
    interface = Web(submit; events, snapshot, catalogue, configure, targeted, service, on_incident)
    server = weblisten(interface, host, port; options...)
    try
        webobserve(interface, events)
        announce(Val(:local), WebLink(weburl(server, host)))
        webpublish(interface, server, publisher, announce; options...)
    catch
        HTTP.forceclose(server)
        rethrow()
    end
end

component(::Type{Web}, options) = serveweb
componentcategory(::Type{Web}) = "Interfaces"
