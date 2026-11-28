const WEBASSETS = joinpath(@__DIR__, "web")
const WEBTYPES = Dict("index.html" => "text/html; charset=utf-8", "style.css" => "text/css; charset=utf-8", "app.js" => "text/javascript; charset=utf-8")

struct WebInterface{F,E,S,C,U,T}
    submit::F
    events::E
    snapshot::S
    catalogue::C
    configure::U
    targeted::T
    runs::Base.Lockable{Dict{String,NamedTuple},ReentrantLock}
    feed::Vector{NamedTuple}
    condition::Threads.Condition
end

function WebInterface(submit; events=nothing, snapshot=Returns((active="main", sessions=(), model=(id="", protocol=""), tools=())), catalogue=Returns((components=(), generation=0)), configure=(name, enabled) -> nothing, targeted=nothing)
    scoped = something(targeted, (; submit=(session, text) -> submit(text), snapshot=session -> snapshot()))
    WebInterface(submit, events, snapshot, catalogue, configure, scoped, Base.Lockable(Dict{String,NamedTuple}()), NamedTuple[], Threads.Condition())
end

function webappend(interface, event)
    lock(interface.condition) do
        push!(interface.feed, event)
        notify(interface.condition; all=true)
    end
end

function webregister(interface, handle::RunHandle)
    id = string(handle.id)
    lock(interface.runs) do runs
        get!(runs, id, (; events=(), done=false))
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
        runs[id] = (; events=(previous.events..., event), done=previous.done || notice.kind === :finished)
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
    HTTP.Response(200, ["Content-Type" => WEBTYPES[name], "Cache-Control" => "no-cache", "X-Content-Type-Options" => "nosniff", "Content-Security-Policy" => "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'"], read(joinpath(WEBASSETS, name)))
end

webresponse(interface, ::Val, ::Val, request, path) = webmissing()
webresponse(interface, ::Val{:GET}, ::Val{:index}, request, path) = webasset("index.html")
webresponse(interface, ::Val{:GET}, ::Val{Symbol("index.html")}, request, path) = webasset("index.html")
webresponse(interface, ::Val{:GET}, ::Val{Symbol("style.css")}, request, path) = webasset("style.css")
webresponse(interface, ::Val{:GET}, ::Val{Symbol("app.js")}, request, path) = webasset("app.js")
webresponse(interface, ::Val{:GET}, ::Val{:components}, request, path) = webjson(200, interface.catalogue())

function webresponse(interface, ::Val{:GET}, ::Val{:state}, request, path)
    state = lock(interface.condition) do
        selected = HTTP.header(request, "X-JuliaForever-Session", "")
        snapshot = isempty(selected) ? interface.snapshot() : webtarget(interface.targeted, Val(:state), Symbol(selected))
        sessions = map(session -> merge(session, (; streaming=webstreaming(interface.feed, session))), snapshot.sessions)
        merge(snapshot, (; sessions, cursor=length(interface.feed)))
    end
    webjson(200, merge(state, interface.catalogue()))
end

webtarget(targeted, ::Val{:state}, session) = targeted.snapshot(session)
webtarget(targeted, ::Val{:submit}, session, text) = targeted.submit(session, text)

function webstreaming(feed, session)
    session.status == "Running" || return ""
    notices = filter(event -> get(event, :run, nothing) == session.run, feed)
    committed = something(findlast(event -> event.kind ∈ ("commit", "finished"), notices), 0)
    join(event.value.text for event in @view(notices[committed + 1:end]) if event.kind == "delta" && event.value.kind == "text")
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

function webresponse(interface, request)
    origin = HTTP.header(request, "Origin", "")
    authority = HTTP.header(request, "Host", "")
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
    interface = WebInterface(submit; events, snapshot, catalogue, configure, targeted)
    webobserve(interface, events)
    HTTP.serve!(request -> webresponse(interface, request), host, port; invokelatest=true, options...)
end
