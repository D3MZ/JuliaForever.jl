struct WebLink
    label::String
    url::String
end
WebLink(url) = WebLink(url, url)

struct WebProxy
    origin::String
    port::Int
end
function (proxy::WebProxy)(target, announce)
    announce(proxy.origin, "Forward $(proxy.origin) to $target with the original Host header")
    proxy
end
Base.close(::WebProxy) = nothing

struct WebPublication
    link::Union{Nothing,WebLink}
    status::String
end

mutable struct WebInvitation
    origin::String
    published::Bool
    token::String
    expires::Int
end

struct Device
    id::String
    label::String
    origin::String
    digest::String
    expires::Int
end

struct Guest
    session::String
    name::String
    joined::Int
    expires::Int
end

struct WebAccess
    guests::Dict{String,Guest}
    invitation::Lockable{WebInvitation,ReentrantLock}
    path::Union{Nothing,String}
    devices::Vector{Device}
    lifetime::Int
    validity::Int
end

websecret() = base64url(rand(RandomDevice(), UInt8, 24))
function WebAccess(path=nothing, settings=DEFAULTS.web)
    WebAccess(Dict{String,Guest}(), Lockable(WebInvitation("", false, "", 0)), path, stored(path, Vector{Device}), settings.device_seconds, settings.invitation_seconds)
end

valid(invite) = !isempty(invite.token) && invite.expires > epoch()
function weblink(access::WebAccess)
    lock(access.invitation) do invite
        valid(invite) ? WebLink(invite.origin, "$(invite.origin)/#access=$(invite.token)") : nothing
    end
end

function issue!(access::WebAccess)
    lock(access.invitation) do invite
        if invite.published && !valid(invite)
            invite.token = websecret()
            invite.expires = epoch() + access.validity
        end
    end
    access
end

function publish!(verify, access::WebAccess, origin)
    lock(access.invitation) do invite
        empty!(access.guests)
        invite.origin = origin
        invite.published = false
        invite.token = ""
    end
    # The HTTPS request must pass the Host check without holding the invitation lock.
    published = verify(origin)
    lock(access.invitation) do invite
        invite.published = published
        issue!(access)
    end
end

const WEB_COOKIE = "__Host-jf"

sametoken(a, b) = ncodeunits(a) == ncodeunits(b) && iszero(mapreduce(xor, |, codeunits(a), codeunits(b); init=0x00))
webunauthorized() = webjson(401, (; authorized=false))

const WEB_GUEST = ScopedValues.ScopedValue(false)

function devices(access)
    lock(access.invitation) do _
        now = epoch()
        [(; device.id, device.label, device.origin, expires=instant(device.expires)) for device in access.devices if !WEB_GUEST[] && device.expires > now]
    end
end

function revoke!(access, id)
    lock(access.invitation) do _
        revoked = !WEB_GUEST[] && any(device -> device.id == id, access.devices)
        if revoked
            filter!(device -> device.id != id, access.devices)
            save!(access.path, access.devices)
        end
        (; revoked)
    end
end

function dispatchcommand(host, selected, ::Val{:devices}, argument)
    access = host.state.value[].access
    parts = split(argument)
    if isempty(parts)
        join([commandsyntax(:devices); ["$(d.label) · $(d.origin)\n$(d.id) · expires $(d.expires)" for d in devices(access)]], "\n\n")
    else
        command, id = parts
        result = dispatchcommand(access, Val(Symbol(command)), id)
        changed!(host, target(hoststate(host), selected))
        result
    end
end

dispatchcommand(access::WebAccess, ::Val{:revoke}, id) = revoke!(access, id)

function webredeem(access, request)
    lock(access.invitation) do invite
        ticket = String(request.body)
        key = bytes2hex(sha256(ticket))
        guest = get(access.guests, key, nothing)
        if guest !== nothing && iszero(guest.joined) && guest.expires > epoch()
            delete!(access.guests, key)
            token = websecret()
            joined = epoch()
            expires = joined + access.lifetime
            access.guests[bytes2hex(sha256(token))] = Guest(guest.session, guest.name, joined, expires)
            webcookie(token, access.lifetime, expires; session=guest.session)
        elseif valid(invite) && sametoken(ticket, invite.token)
            token = websecret()
            label = filter(isprint, HTTP.header(request, "User-Agent", "Browser"))
            expires = epoch() + access.lifetime
            device = Device(string(uuid4()), label, invite.origin, bytes2hex(sha256(token)), expires)
            invite.token = ""
            filter!(device -> device.expires > epoch(), access.devices)
            push!(access.devices, device)
            save!(access.path, access.devices)
            webcookie(token, access.lifetime, expires)
        else
            webunauthorized()
        end
    end
end

function webcookie(token, lifetime, expires; session="")
    response = webjson(200, (; authorized=true, expires, session))
    HTTP.setheader(response, "Set-Cookie" => "$WEB_COOKIE=$token; Path=/; Max-Age=$lifetime; HttpOnly; SameSite=Strict; Secure")
    response
end

function webdevice(access, request)
    prefix = "$WEB_COOKIE="
    lock(access.invitation) do invite
        cookies = (strip(part) for part in eachsplit(HTTP.header(request, "Cookie", ""), ';'))
        tokens = (chopprefix(cookie, prefix) for cookie in cookies if startswith(cookie, prefix))
        digest = bytes2hex(sha256(join(Iterators.take(tokens, 1))))
        guest = get(access.guests, digest, nothing)
        now = epoch()
        if guest !== nothing && guest.joined > 0 && guest.expires > now
            guest
        else
            index = findfirst(d -> d.expires > now && d.origin == invite.origin && sametoken(d.digest, digest), access.devices)
            isnothing(index) ? nothing : access.devices[index]
        end
    end
end

webauthorized(access, request) = webdevice(access, request) !== nothing

function expiring(response, device)
    HTTP.setheader(response, "X-JF-Expires" => string(device.expires))
    response
end

function webwrite(stream, response)
    HTTP.setstatus(stream, response.status)
    foreach(header -> HTTP.setheader(stream, header), response.headers)
    HTTP.startwrite(stream)
    webbody(stream, response.body)
end

webbody(stream, ::HTTP.EmptyBody) = nothing
webbody(stream, body) = write(stream, body)

function webgate(interface, access::WebAccess, handler)
    redeem = HTTP.streamhandler(request -> webredeem(access, request); max_body_bytes=ncodeunits(websecret()))
    stream -> webgate(interface, stream, access, handler, redeem)
end

function webgate(interface, stream, access, handler, redeem)
    request = stream.message
    origin = lock(invite -> invite.origin, access.invitation)
    authority = chopprefix(origin, "https://")
    source = HTTP.header(request, "Origin", "")
    upgrade = WS.isupgrade(request)
    reading = request.method == "GET" && !upgrade
    name = chopprefix(webpath(request), "/")
    if isempty(origin) || lowercase(HTTP.header(request, "Host", "")) != authority || !(source == origin || (reading && isempty(source)))
        webwrite(stream, HTTP.Response(403))
    elseif reading && (name in ("", "index", "index.html") || (haskey(WEBASSETS, name) && !endswith(name, ".jl")))
        asset = isempty(name) ? "index" : name
        webwrite(stream, webasset(asset, request; remote=true, sockets="wss://$authority", theme=webtheme(interface), interface.settings))
    elseif request.method == "POST" && request.target == "/access"
        redeem(stream)
    elseif get(split(name, '/'; keepempty=false), 1, "") == "invitation"
        webwrite(stream, webmissing())
    elseif webauthorized(access, request)
        handler(stream)
    else
        webwrite(stream, webunauthorized())
    end
end
