struct WebPair{P}
    pairing::P
    key::String
    grant::PairGrant
end

function pairendpoint(pair, request; upgrade=false)
    authority = lowercase(HTTP.header(request, "Host", ""))
    gateway = HTTP.header(request, "X-JF-Gateway", "")
    origin = HTTP.header(request, "Origin", "")
    lock(pair.state) do state
        for endpoint in values(state.endpoints)
            endpoint.authority == authority && endpoint.gateway == gateway || continue
            required = upgrade || request.method != "GET"
            (origin == endpoint.origin || (!required && isempty(origin))) && return endpoint
        end
        nothing
    end
end

function webcredential(request, endpoint)
    parts = split(HTTP.header(request, "Cookie", ""), ';')
    prefix = endpoint.cookie * '='
    match = findfirst(part -> startswith(strip(part), prefix), parts)
    match === nothing ? "" : SubString(strip(parts[match]), length(prefix) + 1)
end

function webgrant(pair, endpoint, request)
    credential = webcredential(request, endpoint)
    pairtokenformat(credential) || return nothing
    key = pairkey(credential)
    lock(pair.state) do state
        grant = get(state.grants, key, nothing)
        grant !== nothing && grant.device === endpoint.device ? WebPair(pair, key, grant) : nothing
    end
end

pairdenied() = webjson(403, (; error="This browser is not allowed to make that request."))
pairunauthorized() = webjson(401, (; error="Open a fresh pairing link in jf."))
pairrole(grant) = grant.control ? "control" : "watch"

function webredeem(pair, endpoint, request)
    token = String(request.body)
    key = pairtokenformat(token) ? redeem!(pair, endpoint, token) : nothing
    if key === nothing
        pairunauthorized()
    else
        secure = endpoint.device === PairPhone ? "; Secure" : ""
        response = webjson(200, (; paired=true))
        HTTP.setheader(response, "Set-Cookie" => "$(endpoint.cookie)=$key; Path=/; HttpOnly; SameSite=Strict$secure")
        response
    end
end

function pairresponse(interface, pairing, request)
    endpoint = pairendpoint(pairing, request)
    endpoint === nothing && return pairdenied()
    path = split(first(split(request.target, '?'; limit=2)), '/'; keepempty=false)
    part = get(path, 1, "index")
    if request.method == "GET" && length(path) <= 1 && (part in ("index", "index.html") || haskey(WEBASSETS, part))
        sockets = replace(endpoint.origin, r"^http" => "ws")
        webasset(part, request; paired=true, sockets)
    elseif request.method == "POST" && path == ["pair"]
        webredeem(pairing, endpoint, request)
    else
        access = webgrant(pairing, endpoint, request)
        access === nothing && return pairunauthorized()
        webcatch(() -> pairresponse(interface, access, Val(Symbol(request.method)), Val(Symbol(part)), request, path))
    end
end

pairresponse(interface, access, ::Val, ::Val, request, path) = webmissing()

function websnapshot(interface, selected, access::WebPair)
    snapshot = lock(interface.condition) do
        state = interface.targeted.scoped(access.grant.session)
        sessions = map(session -> webmergeprojection(interface, session), state.sessions)
        merge(state, (; sessions, cursor=length(interface.feed)))
    end
    lock(access.pairing.state) do state
        grant = get(state.grants, access.key, access.grant)
        devices = filter(device -> device.connected, presence(state, grant.session))
        merge(snapshot, (; devices, terminal=state.terminal === grant.session, access=pairrole(grant)))
    end
end

function pairresponse(interface, access, ::Val{:GET}, ::Val{:view}, request, path)
    length(path) <= 2 || return webmissing()
    response = webview(interface, request, path, string(access.grant.session), access)
    # A revocation can wake a blocked poll. Never return that poll's snapshot.
    lock(access.pairing.state) do state
        haskey(state.grants, access.key) ? response : pairunauthorized()
    end
end

function pairresponse(interface, access, ::Val{:GET}, ::Val{:assets}, request, path)
    length(path) == 3 && HTTP.unescapeuri(path[2]) == string(access.grant.session) ? webresponse(interface, Val(:GET), Val(:assets), request, path) : webmissing()
end

function pairresponse(interface, access, ::Val{:POST}, ::Val{:runs}, request, path)
    access.grant.control || return pairdenied()
    length(path) == 1 || return webmissing()
    lock(access.pairing.state) do state
        grant = get(state.grants, access.key, nothing)
        (grant !== nothing && grant.control) || return pairdenied()
        payload = submission(request, assetsource(interface.service(:assets)))
        (payload === nothing || (payload isa AbstractString && isempty(strip(payload)))) && return webjson(400, (; error="Enter a message or attach a file."))
        value = Base.invokelatest(interface.targeted.paired, grant.session, payload)
        webjson(202, value isa RunHandle ? (; session=string(value.session), run=string(value.id)) : (;))
    end
end

function pairresponse(interface, access, ::Val{:POST}, ::Val{:dictation}, request, path)
    access.grant.control || return pairdenied()
    length(path) == 1 || return webmissing()
    response = webresponse(interface, Val(:POST), Val(:dictation), request, path)
    lock(access.pairing.state) do state
        grant = get(state.grants, access.key, nothing)
        grant !== nothing && grant.control ? response : pairdenied()
    end
end

function webpresence(socket, access)
    pair = access.pairing
    timeout = pair.settings.presence_seconds
    interval = max(1, timeout ÷ 3)
    lastseen = Threads.Atomic{UInt64}(time_ns())
    timer = Timer(interval; interval) do _
        allowed = lock(state -> haskey(state.grants, access.key), pair.state)
        if !allowed || time_ns() - lastseen[] >= UInt64(timeout) * 1_000_000_000
            WS.close(socket, WS.CloseFrameBody(1006, ""))
        end
    end
    connected!(pair, access.grant, 1)
    try
        WS.send(socket, JSON.json((; interval)))
        for _ in socket
            lastseen[] = time_ns()
        end
    finally
        close(timer)
        connected!(pair, access.grant, -1)
    end
    nothing
end

function pairupgrade(pairing, stream)
    request = stream.message
    endpoint = pairendpoint(pairing, request; upgrade=true)
    access = endpoint === nothing ? nothing : webgrant(pairing, endpoint, request)
    if request.target != "/presence" || access === nothing
        HTTP.setstatus(stream, access === nothing ? 401 : 404)
        HTTP.startwrite(stream)
    else
        # The phone's browser origin is HTTPS; the verified gateway hop is loopback HTTP.
        WS.upgrade(socket -> webpresence(socket, access), stream; check_origin=(_, origin) -> origin == endpoint.origin, maxframesize=125, maxfragmentation=1)
    end
    nothing
end
