const WEBASSETS = let
    # Embed the UI files so the compiled launcher does not need a source checkout.
    views = joinpath(@__DIR__, "webviews.jl")
    css = joinpath(@__DIR__, "web", "style.css")
    js = joinpath(@__DIR__, "web", "app.js")
    foreach(include_dependency, (views, css, js))
    (; views=read(views, String), css=read(css, String), js=read(js, String))
end
const WEBTYPES = Dict("index.html" => "text/html; charset=utf-8", "style.css" => "text/css; charset=utf-8", "app.js" => "text/javascript; charset=utf-8")
const WEBVIEWS = Base.Lockable(Ref(false))

function loadwebviews!()
    lock(WEBVIEWS) do loaded
        loaded[] || Base.include_string(@__MODULE__, WEBASSETS.views, joinpath(@__DIR__, "webviews.jl"))
        loaded[] = true
    end
end

emptywebsession(id) = (; id, title=id, events=(), streaming="", status="Ready", run=nothing, pending=(), usage=merge(EMPTYUSAGE, (; cost=nothing)))
webtitle(session, events) = get([first(split(event.content, '\n')) for event in events if event.type == "UserMessage"], 1, session.title)
webprojection(previous, ::Val, event) = previous
webprojection(previous, ::Val{:started}, event) = merge(previous, (; status="Running", run=something(previous.run, event.run), pending=Tuple(union(previous.pending, (event.run,)))))
webprojection(previous, ::Val{:snapshot}, event) = merge(previous, (; events=event.value.events, title=webtitle(previous, event.value.events)))
webprojection(previous, ::Val{:commit}, event) = merge(previous, (; events=event.value.events, title=webtitle(previous, event.value.events), streaming="", status="Running", run=event.run))
function webprojection(previous, ::Val{:finished}, event)
    pending = filter(!isequal(event.run), previous.pending)
    merge(previous, (; events=event.value.events, title=webtitle(previous, event.value.events), streaming="", status=isempty(pending) ? "Complete" : "Queued", run=event.run, pending))
end
function webprojection(previous, ::Val{:failed}, event)
    pending = filter(!isequal(event.run), previous.pending)
    merge(previous, (; streaming="", status=isempty(pending) ? "Failed" : "Queued", run=event.run, pending))
end
webprojection(previous, ::Val{:usage}, event) = merge(previous, (; usage=event.value))
webprojection(previous, ::Val{:delta}, event) = webdelta(previous, Val(Symbol(event.value.kind)), event)
webdelta(previous, ::Val, event) = previous
webdelta(previous, ::Val{:text}, event) = merge(previous, (; streaming=previous.streaming * event.value.text, status="Streaming", run=event.run))

struct WebInterface{F,E,S,C,U,T}
    submit::F
    events::E
    snapshot::S
    catalogue::C
    configure::U
    targeted::T
    runs::Base.Lockable{Dict{String,NamedTuple},ReentrantLock}
    feed::Vector{NamedTuple}
    projections::Dict{String,NamedTuple}
    condition::Threads.Condition
end

function WebInterface(submit; events=nothing, snapshot=Returns((active="main", sessions=(), model=(id="", protocol=""), tools=())), catalogue=Returns((components=(), generation=0)), configure=(name, enabled) -> nothing, targeted=nothing)
    scoped = something(targeted, (; submit=(session, text) -> submit(text), snapshot=session -> snapshot()))
    WebInterface(submit, events, snapshot, catalogue, configure, scoped, Base.Lockable(Dict{String,NamedTuple}()), NamedTuple[], Dict{String,NamedTuple}(), Threads.Condition())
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
    projections[event.session] = webprojection(previous, Val(Symbol(event.kind)), event)
end

function webregister(interface, handle::RunHandle)
    id = string(handle.id)
    lock(interface.runs) do runs
        get!(runs, id, (; events=(), done=false))
    end
    lock(interface.condition) do
        initial = jsonview(handle.initial)
        get!(interface.projections, string(handle.session), merge(emptywebsession(string(handle.session)), (; events=initial.events)))
    end
    id
end

webregister(interface, ::Val{:started}, notice) = webregister(interface, notice.value)
webregister(interface, ::Val, notice) = notice.run
webnotice(notice, ::Val) = noticeview(notice)
webnotice(notice, ::Val{:usage}) = (; session=string(notice.session), run=string(notice.run), kind="usage", value=notice.value)

function webrecord(interface, notice::Notice)
    webregister(interface, Val(notice.kind), notice)
    id, event = string(notice.run), webnotice(notice, Val(notice.kind))
    lock(interface.runs) do runs
        previous = get(runs, id, (; events=(), done=false))
        runs[id] = (; events=(previous.events..., event), done=previous.done || notice.kind in (:finished, :failed))
    end
    webappend(interface, event)
end

function webobserve(interface, events::Channel)
    Threads.@spawn for notice in events
        webrecord(interface, notice)
    end
end

webobserve(interface, events::Nothing) = events
webtrack(interface, handle::RunHandle) = webtrack(interface, handle, interface.events)
webtrack(interface, handle::RunHandle, ::Channel) = webregister(interface, handle)
webtrack(interface, handle::RunHandle, ::Nothing) = (webregister(interface, handle); webobserve(interface, handle.events); string(handle.id))
webvalue(session::Session) = (; session=string(session.id), kind="snapshot", value=jsonview(session))
webvalue(value) = (; kind="status", value=string(value))

function webtrack(interface, value)
    id = string(gensym(:command))
    event = merge((; run=id), webvalue(value))
    lock(interface.runs) do runs
        runs[id] = (; events=(event,), done=true)
    end
    webappend(interface, event)
    id
end

websubmission(interface, handle::RunHandle) = (; run=webtrack(interface, handle), session=string(handle.session))
websubmission(interface, session::Session) = (; run=webtrack(interface, session), session=string(session.id))
websubmission(interface, value) = (; run=webtrack(interface, value))
webjson(status, value) = HTTP.Response(status, ["Content-Type" => "application/json", "Cache-Control" => "no-store", "X-Content-Type-Options" => "nosniff"], JSON.json(value))
webmissing() = webjson(404, (; error="Not found."))

function webasset(name)
    haskey(WEBTYPES, name) || return webmissing()
    HTTP.Response(200, ["Content-Type" => WEBTYPES[name], "Cache-Control" => "no-cache", "X-Content-Type-Options" => "nosniff", "Content-Security-Policy" => "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'"], webcontent(Val(Symbol(name))))
end

webcontent(::Val{Symbol("style.css")}) = WEBASSETS.css
webcontent(::Val{Symbol("app.js")}) = WEBASSETS.js
webcontent(::Val{Symbol("index.html")}) = (loadwebviews!(); Base.invokelatest(webpage))

webresponse(interface, ::Val, ::Val, request, path) = webmissing()
webresponse(interface, ::Val{:GET}, ::Val{:index}, request, path) = webasset("index.html")
webresponse(interface, ::Val{:GET}, ::Val{Symbol("index.html")}, request, path) = webasset("index.html")
webresponse(interface, ::Val{:GET}, ::Val{Symbol("style.css")}, request, path) = webasset("style.css")
webresponse(interface, ::Val{:GET}, ::Val{Symbol("app.js")}, request, path) = webasset("app.js")
webresponse(interface, ::Val{:GET}, ::Val{:components}, request, path) = webjson(200, interface.catalogue())

function webresponse(interface, ::Val{:GET}, ::Val{:state}, request, path)
    webjson(200, websnapshot(interface, HTTP.header(request, "X-JuliaForever-Session", "")))
end

function websnapshot(interface, selected="")
    lock(interface.condition) do
        snapshot = isempty(selected) ? interface.snapshot() : webtarget(interface.targeted, Val(:state), Symbol(selected))
        sources = merge(interface.projections, Dict(session.id => session for session in snapshot.sessions))
        sessions = map(sort(collect(values(sources)); by=session -> session.id)) do session
            projected = get(interface.projections, session.id, emptywebsession(session.id))
            merge(session, (; streaming=webstreaming(projected, session), status=webstatus(projected, session)))
        end
        names = getproperty.(sessions, :id)
        active = get(Dict(name => name for name in names), isempty(selected) ? snapshot.active : selected, get(names, 1, snapshot.active))
        merge(snapshot, interface.catalogue(), (; active, sessions, cursor=length(interface.feed)))
    end
end

webtarget(targeted, ::Val{:state}, session) = targeted.snapshot(session)
webtarget(targeted, ::Val{:submit}, session, text) = targeted.submit(session, text)

webstreaming(projected, session) = session.status ∈ ("Running", "Streaming", "Stopping") && projected.run == session.run ? projected.streaming : ""
webstatus(projected, session) = webstatus(Val(projected.run == session.run), Val(Symbol(projected.status)), projected, session)
webstatus(::Val, ::Val, projected, session) = session.status

function webstatus(::Val{true}, ::Union{Val{:Complete},Val{:Queued}}, projected, session)
    pending = filter(!isequal(projected.run), get(session, :pending, get(projected, :pending, ())))
    cancelled = session.status ∈ ("Stopping", "Stopped")
    isempty(pending) ? (cancelled ? "Stopped" : "Complete") : (cancelled ? "Stopping" : "Queued")
end

function webresponse(interface, ::Val{:POST}, ::Val{:runs}, request, path)
    text = String(request.body)
    isempty(strip(text)) && return webjson(400, (; error="Enter a message or command."))
    selected = HTTP.header(request, "X-JuliaForever-Session", "")
    value = isempty(selected) ? Base.invokelatest(interface.submit, text) : Base.invokelatest(webtarget, interface.targeted, Val(:submit), Symbol(selected), text)
    webjson(202, websubmission(interface, value))
end

function webresponse(interface, ::Val{:GET}, ::Val{:runs}, request, path)
    length(path) == 2 || return webmissing()
    state = lock(runs -> get(runs, HTTP.unescapeuri(path[2]), nothing), interface.runs)
    state === nothing && return webmissing()
    webjson(200, state)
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

function webfeed(interface, offset, waiting)
    lock(interface.condition) do
        0 <= offset <= length(interface.feed) || return nothing
        timer = Timer(25) do _
            lock(() -> notify(interface.condition; all=true), interface.condition)
        end
        waiting && offset == length(interface.feed) && wait(interface.condition)
        close(timer)
        (; next=length(interface.feed), events=Tuple(@view interface.feed[offset + 1:end]))
    end
end

function webresponse(interface, ::Val{:GET}, ::Val{:events}, request, path)
    offset = tryparse(Int, get(path, 2, "0"))
    offset === nothing && return webjson(400, (; error="Invalid event cursor."))
    state = webfeed(interface, offset, occursin("wait=true", request.target))
    state === nothing && return webjson(400, (; error="Invalid event cursor."))
    webjson(200, state)
end

function webresponse(interface, ::Val{:GET}, ::Val{:view}, request, path)
    loadwebviews!()
    query = HTTP.URIs.queryparams(HTTP.URI(request.target))
    offset = tryparse(Int, get(path, 2, string(lock(() -> length(interface.feed), interface.condition))))
    offset === nothing && return webjson(400, (; error="Invalid event cursor."))
    feed = webfeed(interface, offset, get(query, "wait", "false") == "true")
    feed === nothing && return webjson(400, (; error="Invalid event cursor."))
    snapshot = websnapshot(interface, HTTP.header(request, "X-JuliaForever-Session", ""))
    notices = lock(interface.condition) do
        [event.value for event in @view(interface.feed[offset + 1:snapshot.cursor]) if event.kind == "status"]
    end
    view = Base.invokelatest(webviews, snapshot; sessionquery=get(query, "sessions", ""), componentquery=get(query, "components", ""), componentfilter=get(query, "filter", "All"), commandquery=get(query, "commands", ""))
    webjson(200, merge(view, (; snapshot.cursor, notices)))
end

function webresponse(interface, request; loopback=false)
    origin = HTTP.header(request, "Origin", "")
    authority = HTTP.header(request, "Host", "")
    # A loopback listener alone does not keep a browser from using a rebound hostname.
    loopback && !occursin(r"^(127\.0\.0\.1|localhost|\[::1\])(:[0-9]{1,5})?$"i, authority) && return webjson(403, (; error="A loopback Host is required."))
    request.method == "POST" && !isempty(origin) && origin ∉ ("http://$authority", "https://$authority") && return webjson(403, (; error="A same-origin request is required."))
    path = split(first(split(request.target, '?')), '/'; keepempty=false)
    try
        webresponse(interface, Val(Symbol(request.method)), Val(Symbol(get(path, 1, "index"))), request, path)
    catch error
        error isa ArgumentError && return webjson(400, (; error=error.msg))
        error isa Union{KeyError,BoundsError,JSON.ParseError} && return webjson(400, (; error="Invalid request."))
        @error "Web request failed" exception=(error, catch_backtrace())
        webjson(500, (; error="The request failed."))
    end
end

function serveweb(submit; host="127.0.0.1", port=8080, events=nothing, snapshot=Returns((active="main", sessions=(), model=(id="", protocol=""), tools=())), catalogue=Returns((components=(), generation=0)), configure=(name, enabled) -> nothing, targeted=nothing, options...)
    loadwebviews!()
    interface = WebInterface(submit; events, snapshot, catalogue, configure, targeted)
    webobserve(interface, events)
    loopback = host in ("127.0.0.1", "localhost", "::1")
    HTTP.serve!(request -> webresponse(interface, request; loopback), host, port; invokelatest=true, options...)
end
