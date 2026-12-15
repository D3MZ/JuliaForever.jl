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

struct WebAccess
    invitation::Lockable{WebInvitation,ReentrantLock}
    path::Union{Nothing,String}
    devices::Vector{Device}
    lifetime::Int
    validity::Int
end

websecret() = base64url(rand(RandomDevice(), UInt8, 24))
function WebAccess(path=nothing, settings=DEFAULTS.web)
    WebAccess(Lockable(WebInvitation("", "", 0)), path, stored(path, Vector{Device}), settings.device_seconds, settings.invitation_seconds)
end

valid(invite) = !isempty(invite.token) && invite.expires > epoch()
function weblink(access::WebAccess)
    lock(access.invitation) do invite
        valid(invite) ? WebLink(invite.origin, "$(invite.origin)/#access=$(invite.token)") : nothing
    end
end

function issue!(access::WebAccess)
    lock(access.invitation) do invite
        if !isempty(invite.origin) && !valid(invite)
            invite.token = websecret()
            invite.expires = epoch() + access.validity
        end
    end
    access
end

function publish!(access::WebAccess, origin)
    lock(access.invitation) do invite
        invite.origin = something(origin, "")
        invite.token = ""
        issue!(access)
    end
end

const WEB_COOKIE = "__Host-jf"

sametoken(a, b) = ncodeunits(a) == ncodeunits(b) && iszero(mapreduce(xor, |, codeunits(a), codeunits(b); init=0x00))
webunauthorized() = failure(401, "Open a fresh HTTPS link from jf.")

function devices(access)
    lock(access.invitation) do _
        [(; device.id, device.label, device.origin, expires=instant(device.expires)) for device in access.devices if device.expires > epoch()]
    end
end

function revoke!(access, id)
    lock(access.invitation) do _
        index = findfirst(device -> device.id == id, access.devices)
        if index === nothing
            InvalidCommand("Choose a paired device.")
        else
            deleteat!(access.devices, index)
            save!(access.path, access.devices)
            "Revoked."
        end
    end
end

function dispatchcommand(host, selected, ::Val{:devices}, argument)
    access = host.state.value[].access
    parts = split(argument)
    if isempty(parts)
        join([commandsyntax(:devices); ["$(d.label) · $(d.origin)\n$(d.id) · expires $(d.expires)" for d in devices(access)]], "\n\n")
    elseif length(parts) == 2 && first(parts) == "revoke"
        result = revoke!(access, last(parts))
        changed!(host, target(hoststate(host), selected))
        result
    else
        InvalidCommand(commandsyntax(:devices))
    end
end

function webredeem(access, request)
    lock(access.invitation) do invite
        if valid(invite) && sametoken(String(request.body), invite.token)
            token = websecret()
            label = filter(isprint, HTTP.header(request, "User-Agent", "Browser"))
            expires = epoch() + access.lifetime
            device = Device(string(uuid4()), label, invite.origin, bytes2hex(sha256(token)), expires)
            invite.token = ""
            filter!(device -> device.expires > epoch(), access.devices)
            push!(access.devices, device)
            save!(access.path, access.devices)
            response = webjson(200, (; authorized=true, expires))
            HTTP.setheader(response, "Set-Cookie" => "$WEB_COOKIE=$token; Path=/; Max-Age=$(access.lifetime); HttpOnly; SameSite=Strict; Secure")
            response
        else
            webunauthorized()
        end
    end
end

function webdevice(access, request)
    prefix = "$WEB_COOKIE="
    lock(access.invitation) do invite
        cookies = (strip(part) for part in eachsplit(HTTP.header(request, "Cookie", ""), ';'))
        for cookie in cookies
            if startswith(cookie, prefix)
                digest = bytes2hex(sha256(chopprefix(cookie, prefix)))
                index = findfirst(d -> d.expires > epoch() && d.origin == invite.origin && sametoken(d.digest, digest), access.devices)
                return index === nothing ? nothing : access.devices[index]
            end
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
    write(stream, response.body)
end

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
        webwrite(stream, failure(403, "A same-origin HTTPS request is required."))
    elseif reading && (name in ("", "index", "index.html") || (haskey(WEBASSETS, name) && !endswith(name, ".jl")))
        asset = isempty(name) ? "index" : name
        webwrite(stream, webasset(asset, request; remote=true, sockets="wss://$authority", theme=webtheme(interface)))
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
