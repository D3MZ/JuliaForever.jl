include("workspace.jl")
include("assets.jl")
include("voice.jl")
include("themes.jl")

webassetdata(content) = (; content, etag="\"$(bytes2hex(sha256(content)))\"")
const WEBASSETS = merge(Dict(name => begin
    path = joinpath(@__DIR__, name)
    include_dependency(path)
    webassetdata(read(path, String))
end for name in ("views.jl", "style.css", "app.js", "composer.js", "workspace.js", "audio.js", "capture.js", "access.js", "themes.js")), Dict("themes.css" => webassetdata(webthemesheet())))
const WEBVIEWS = Base.Lockable(Ref(false))

function loadwebviews!()
    lock(WEBVIEWS) do loaded
        loaded[] || Base.include_string(@__MODULE__, WEBASSETS["views.jl"].content, joinpath(@__DIR__, "views.jl"))
        loaded[] = true
    end
end

emptywebsession(id) = (; id, chat=id, title=id, events=JSONEvent[], streaming=IOBuffer(), status="Ready", run=nothing, pending=(), usage=merge(EMPTYUSAGE, (; cost=nothing)))
function webtitle(events, fallback)
    prompt = findfirst(event -> event.type == "UserMessage", events)
    first(split(prompt === nothing || isempty(strip(events[prompt].content)) ? fallback : events[prompt].content, '\n'; limit=2))
end
webprojection(previous, ::Val, event) = previous
webprojection(previous, ::Val{:started}, event) = merge(previous, (; status="Running", run=something(previous.run, event.run), pending=Tuple(union(previous.pending, (event.run,)))))
webprojection(previous, ::Val{:snapshot}, event) = merge(previous, (; events=event.value.events))
webprojection(previous, ::Val{:commit}, event) = merge(previous, (; events=event.value.events, streaming=IOBuffer(), status="Running", run=event.run))
function webprojection(previous, ::Val{:finished}, event)
    pending = filter(!isequal(event.run), previous.pending)
    merge(previous, (; events=event.value.events, streaming=IOBuffer(), status=isempty(pending) ? "Complete" : "Queued", run=event.run, pending))
end
function webprojection(previous, ::Val{:failed}, event)
    pending = filter(!isequal(event.run), previous.pending)
    merge(previous, (; streaming=IOBuffer(), status=isempty(pending) ? "Failed" : "Queued", run=event.run, pending))
end
webprojection(previous, ::Val{:usage}, event) = merge(previous, (; usage=event.value))
webprojection(previous, ::Val{:delta}, event) = webdelta(previous, Val(Symbol(event.value.kind)), event)
webdelta(previous, ::Val, event) = previous
function webdelta(previous, ::Val{:text}, event)
    write(previous.streaming, event.value.text)
    merge(previous, (; status="Streaming", run=event.run))
end

struct Web{F,E,S,C,U,T,P}
    submit::F
    events::E
    snapshot::S
    catalogue::C
    configure::U
    targeted::T
    service::P
    runs::Base.Lockable{Dict{String,NamedTuple},ReentrantLock}
    feed::Vector{NamedTuple}
    projections::Dict{String,NamedTuple}
    condition::Threads.Condition
end

const WebInterface = Web

function Web(submit; events=nothing, snapshot=Returns((active="main", sessions=(), model=(id="", protocol=""), tools=())), catalogue=Returns((components=(), generation=0)), configure=(name, enabled) -> nothing, targeted=nothing, service=Returns(nothing))
    fallback = (; submit=(session, text) -> submit(text), snapshot=session -> snapshot(), asset=(session, id) -> nothing, exists=Returns(true), chat=identity)
    scoped = merge(fallback, something(targeted, (;)))
    Web(submit, events, snapshot, catalogue, configure, scoped, service, Base.Lockable(Dict{String,NamedTuple}()), NamedTuple[], Dict{String,NamedTuple}(), Threads.Condition())
end

function webappend(interface, event)
    lock(interface.condition) do
        push!(interface.feed, event)
        webproject!(interface.projections, event, Val(haskey(event, :session)))
        notify(interface.condition; all=true)
    end
end

webproject!(projections, event, ::Val{false}) = projections
function webproject!(projections, event, ::Val{true})
    previous = get(projections, event.session, emptywebsession(event.session))
    projections[event.session] = merge(webprojection(previous, Val(Symbol(event.kind)), event), (; chat=get(event, :chat, previous.chat)))
end

emptywebrun() = (; events=NamedTuple[], done=false)
webnotice(notice, ::Val) = noticeview(notice)
webnotice(notice, ::Val{:usage}) = (; session=string(notice.session), chat=string(notice.chat), run=string(notice.run), kind="usage", value=notice.value)

webrecord(interface, notice::Notice) = webrecord(interface, notice, Val(notice.kind))
webrecord(interface, notice, ::Val{:workspace}) = webappend(interface, (; kind="workspace", session=string(notice.session)))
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
        webrecord(interface, notice)
    end
end

webobserve(interface, events::Nothing) = events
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
webaccepted(interface, failure::InvalidCommand) = webjson(400, (; error=failure.message))
webjson(status, value) = HTTP.Response(status, ["Content-Type" => "application/json", "Cache-Control" => "no-store", "X-Content-Type-Options" => "nosniff"], JSON.json(value))
webmissing() = webjson(404, (; error="Not found."))

function webasset(name, request; remote=false, sockets="ws: wss:", theme=first(Tachikoma.ALL_THEMES))
    if name in ("index", "index.html")
        headers = ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store", "X-Content-Type-Options" => "nosniff",
            "Content-Security-Policy" => "default-src 'self'; connect-src 'self' $sockets; img-src 'self' data: blob:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
            "Permissions-Policy" => "microphone=(self)", "Referrer-Policy" => "no-referrer"]
        HTTP.Response(200, headers, Base.invokelatest(webpage, remote; theme))
    elseif haskey(WEBASSETS, name) && !endswith(name, ".jl")
        (; content, etag) = WEBASSETS[name]
        mime = endswith(name, ".js") ? "text/javascript" : "text/css"
        headers = ["Content-Type" => "$mime; charset=utf-8", "Cache-Control" => "private, no-cache", "ETag" => etag, "X-Content-Type-Options" => "nosniff"]
        HTTP.header(request, "If-None-Match", "") == etag ? HTTP.Response(304, headers, "") : HTTP.Response(200, headers, content)
    else
        webmissing()
    end
end

webresponse(interface, ::Val, ::Val, request, path) = webmissing()
webresponse(interface, ::Val{:GET}, ::Val, request, path) = length(path) <= 1 ? webasset(get(path, 1, "index"), request) : webmissing()
webresponse(interface, ::Val{:GET}, ::Union{Val{:index},Val{Symbol("index.html")}}, request, path) =
    length(path) <= 1 ? webasset(get(path, 1, "index"), request; theme=webtheme(interface)) : webmissing()
webresponse(interface, ::Val{:GET}, ::Val{:components}, request, path) = webjson(200, interface.catalogue())

websessionid(request) = HTTP.unescapeuri(HTTP.header(request, "X-JuliaForever-Session", ""))

function webresponse(interface, ::Val{:GET}, ::Val{:state}, request, path)
    webjson(200, websnapshot(interface, websessionid(request)))
end

function websnapshot(interface, selected="")
    lock(interface.condition) do
        snapshot = isempty(selected) ? interface.snapshot() : interface.targeted.snapshot(Symbol(selected))
        sources = merge(Dict(id => projected for (id, projected) in interface.projections if id == projected.chat), Dict(session.id => session for session in snapshot.sessions))
        sessions = map(session -> webmergeprojection(interface, session), sort(collect(values(sources)); by=session -> session.id))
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

function webstreaming(projected, session)
    if session.status ∈ ("Running", "Streaming", "Stopping") && projected.run == session.run
        seekstart(projected.streaming)
        text = read(projected.streaming, String)
        seekend(projected.streaming)
        text
    else
        ""
    end
end
webstatus(projected, session) = webstatus(Val(projected.run == session.run), Val(Symbol(projected.status)), projected, session)
webstatus(::Val, ::Val, projected, session) = session.status

function webstatus(::Val{true}, ::Union{Val{:Complete},Val{:Queued}}, projected, session)
    pending = filter(!isequal(projected.run), get(session, :pending, get(projected, :pending, ())))
    cancelled = session.status ∈ ("Stopping", "Stopped")
    isempty(pending) ? (cancelled ? "Stopped" : "Complete") : (cancelled ? "Stopping" : "Queued")
end

function webresponse(interface, ::Val{:POST}, ::Val{:runs}, request, path)
    id = websessionid(request)
    selected = isempty(id) ? nothing : Symbol(id)
    available = selected === nothing || interface.targeted.exists(selected)
    payload = available ? submission(request, assetsource(interface.service(:assets))) : nothing
    if !available
        webjson(400, (; error="Choose an existing session."))
    elseif payload === nothing || (payload isa AbstractString && isempty(strip(payload)))
        webjson(400, (; error="Enter a message or attach a file."))
    else
        value = selected === nothing ? Base.invokelatest(interface.submit, payload) : Base.invokelatest(interface.targeted.submit, selected, payload)
        webaccepted(interface, value)
    end
end

function webresponse(interface, ::Val{:GET}, ::Val{:runs}, request, path)
    length(path) == 2 || return webmissing()
    lock(interface.runs) do runs
        state = get(runs, HTTP.unescapeuri(path[2]), nothing)
        state === nothing ? webmissing() : webjson(200, state)
    end
end

function webresponse(interface, ::Val{:POST}, ::Val{:components}, request, path)
    length(path) == 2 || return webmissing()
    name = HTTP.unescapeuri(path[2])
    entries = Dict(entry.id => entry for entry in interface.catalogue().components)
    haskey(entries, name) || return webmissing()
    payload = JSON.parse(String(request.body))
    payload isa AbstractDict && get(payload, "enabled", nothing) isa Bool || return webjson(400, (; error="Expected an enabled boolean."))
    entry = entries[name]
    entry.required && !payload["enabled"] && return webjson(409, (; error=entry.reason))
    interface.configure(Symbol(name), payload["enabled"])
    result = interface.catalogue()
    webappend(interface, (; kind="components", value=result))
    webjson(200, result)
end

function webwait(interface, offset, waiting)
    0 <= offset <= length(interface.feed) || return false
    if waiting && offset == length(interface.feed)
        timer = Timer(_ -> lock(() -> notify(interface.condition; all=true), interface.condition), 25)
        try wait(interface.condition) finally close(timer) end
    end
    true
end

function webresponse(interface, ::Val{:GET}, ::Val{:events}, request, path)
    offset = tryparse(Int, get(path, 2, "0"))
    offset === nothing && return webjson(400, (; error="Invalid event cursor."))
    state = lock(interface.condition) do
        webwait(interface, offset, occursin("wait=true", request.target)) || return nothing
        (; next=length(interface.feed), events=interface.feed[offset + 1:end])
    end
    state === nothing && return webjson(400, (; error="Invalid event cursor."))
    webjson(200, state)
end

function webresponse(interface, ::Val{:GET}, ::Val{:view}, request, path)
    selected = websessionid(request)
    loadwebviews!()
    query = HTTP.URIs.queryparams(HTTP.URI(request.target))
    offset = tryparse(Int, get(path, 2, string(lock(() -> length(interface.feed), interface.condition))))
    offset === nothing && return webjson(400, (; error="Invalid event cursor."))
    waiting = get(query, "wait", "false") == "true"
    batch = lock(interface.condition) do
        webwait(interface, offset, waiting) ? (; cursor=length(interface.feed), events=interface.feed[offset + 1:end]) : nothing
    end
    if batch === nothing
        webjson(400, (; error="Invalid event cursor."))
    elseif waiting && !isempty(selected) && all(event -> event.kind in ("delta", "account"), batch.events)
        text = [event for event in batch.events if event.kind == "delta" && event.chat == selected && event.value.kind == "text"]
        delta = join(event.value.text for event in text if event.session == selected)
        deltas = [(; id=event.session, event.value.text) for event in text if event.session != selected]
        webjson(200, (; active=selected, batch.cursor, delta, deltas))
    else
        snapshot = websnapshot(interface, selected)
        view = Base.invokelatest(webviews, snapshot; sessionquery=get(query, "sessions", ""), componentquery=get(query, "components", ""), componentfilter=get(query, "filter", "All"), commandquery=get(query, "commands", ""))
        webjson(200, merge(view, (; snapshot.cursor, theme=webtheme(interface).name, notices=webnotices(interface, offset, snapshot.cursor))))
    end
end

function webnotices(interface, offset, cursor)
    lock(interface.condition) do
        [event.value for event in @view(interface.feed[offset + 1:cursor]) if event.kind == "status"]
    end
end

function webdenial(request, loopback; upgrade=false)
    origin = HTTP.header(request, "Origin", "")
    authority = HTTP.header(request, "Host", "")
    # Guard loopback HTTP and WebSocket requests against rebinding and cross-origin access.
    localhost = occursin(r"^(127\.0\.0\.1|localhost|\[::1\])(:[0-9]{1,5})?$"i, authority)
    sameorigin = origin in ("http://$authority", "https://$authority")
    if loopback && !localhost
        webjson(403, (; error="A loopback Host is required."))
    elseif !sameorigin && (upgrade || (request.method == "POST" && !isempty(origin)))
        webjson(403, (; error="A same-origin request is required."))
    end
end

function webresponse(interface, request; loopback=false)
    denied = webdenial(request, loopback)
    denied === nothing || return denied
    path = split(first(split(request.target, '?')), '/'; keepempty=false)
    webcatch(() -> webresponse(interface, Val(Symbol(request.method)), Val(Symbol(get(path, 1, "index"))), request, path))
end

function webcatch(operation)
    try
        operation()
    catch error
        error isa ArgumentError && return webjson(400, (; error=error.msg))
        error isa Union{KeyError,BoundsError,JSON.ParseError} && return webjson(400, (; error="Invalid request."))
        @error "Web request failed" exception=(error, catch_backtrace())
        webjson(500, (; error="The request failed."))
    end
end

function webupgrade(interface, stream, loopback)
    request = stream.message
    uri = HTTP.URI(request.target)
    launcher = interface.service(:live_voice)
    denial = webdenial(request, loopback; upgrade=true)
    session = Symbol(get(HTTP.URIs.queryparams(uri), "session", ""))
    if denial !== nothing || uri.path != "/live-voice" || !(launcher isa SessionLauncher) || !interface.targeted.exists(session)
        HTTP.setstatus(stream, denial === nothing ? 404 : denial.status)
        HTTP.startwrite(stream)
    else
        WS.upgrade(socket -> webvoice(socket, launcher), stream; maxframesize=128 * 1024)
    end
    nothing
end

include("access.jl")

@kwdef struct WebSettings
    enabled::Bool = DEFAULTS.web.enabled
    port::Int = DEFAULTS.web.port
    standalone_port::Int = DEFAULTS.web.standalone_port
end

webgate(interface, ::Nothing, handler) = handler

function weblisten(interface, host, port; access=nothing, max_body_bytes=nothing, options...)
    loopback = access === nothing && host in ("127.0.0.1", "localhost", "::1")
    respond = request -> webresponse(interface, request; loopback)
    buffered = max_body_bytes === nothing ? HTTP.streamhandler(respond) : HTTP.streamhandler(respond; max_body_bytes)
    handler = stream -> WS.isupgrade(stream.message) ? webupgrade(interface, stream, loopback) : buffered(stream)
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
issue!(web) = nothing

stopweb(web) = close(web)
stopweb(web::HTTP.Server) = HTTP.forceclose(web)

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
end

weburl(server, host="127.0.0.1") = "http://$(host == "::1" ? "[::1]" : host):$(HTTP.port(server))"

webpublish(interface, server, ::Nothing, announce; options...) = server
function webpublish(interface, server, publish, announce; options...)
    access = WebAccess()
    # The publisher never receives the unrestricted loopback listener.
    origin = weblisten(interface, "127.0.0.1", 0; access, options...)
    tunnel = try
        publish(weburl(origin), (url, status) -> begin
            publish!(access, url)
            announce(Val(:remote), WebPublication(weblink(access), status))
        end)
    catch
        HTTP.forceclose(origin)
        rethrow()
    end
    if tunnel === nothing
        HTTP.forceclose(origin)
        server
    else
        PublishedWeb(server, origin, tunnel, access)
    end
end

function serveweb(submit; host="127.0.0.1", port=DEFAULTS.web.standalone_port, events=nothing, snapshot=Returns((active="main", sessions=(), model=(id="", protocol=""), tools=())), catalogue=Returns((components=(), generation=0)), configure=(name, enabled) -> nothing, targeted=nothing, service=Returns(nothing), publisher=nothing, announce=Returns(nothing), options...)
    loadwebviews!()
    interface = Web(submit; events, snapshot, catalogue, configure, targeted, service)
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

builtin!(:web, _ -> serveweb; name="Web", description="Present this browser interface and HTTP API.", category="Interfaces")
