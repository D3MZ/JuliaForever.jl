struct WebLink
    label::String
    url::String
end
WebLink(url) = WebLink(url, url)

struct WebPublication
    link::Union{Nothing,WebLink}
    status::String
end

mutable struct WebInvitation
    origin::String
    token::String
end

struct WebAccess
    invitation::Base.Lockable{WebInvitation,ReentrantLock}
    credential::String
end

websecret() = base64url(rand(RandomDevice(), UInt8, 24))
WebAccess() = WebAccess(Base.Lockable(WebInvitation("", "")), websecret())

function weblink(access::WebAccess)
    lock(access.invitation) do invite
        isempty(invite.token) ? nothing : WebLink(invite.origin, "$(invite.origin)/#access=$(invite.token)")
    end
end

function issue!(access::WebAccess)
    lock(access.invitation) do invite
        !isempty(invite.origin) && isempty(invite.token) && (invite.token = websecret())
    end
    nothing
end

function publish!(access::WebAccess, origin)
    lock(access.invitation) do invite
        invite.origin = something(origin, "")
        invite.token = origin === nothing ? "" : websecret()
    end
    nothing
end

const WEB_COOKIE = "__Host-jf"

sametoken(a, b) = ncodeunits(a) == ncodeunits(b) && iszero(mapreduce(xor, |, codeunits(a), codeunits(b); init=0x00))
webunauthorized() = webjson(401, (; error="Open a fresh HTTPS link from jf."))

function webredeem(access, request)
    allowed = lock(access.invitation) do invite
        if !isempty(invite.token) && sametoken(String(request.body), invite.token)
            invite.token = ""
            true
        else
            false
        end
    end
    allowed || return webunauthorized()
    response = webjson(200, (; authorized=true))
    HTTP.setheader(response, "Set-Cookie" => "$WEB_COOKIE=$(access.credential); Path=/; HttpOnly; SameSite=Strict; Secure")
    response
end

function webauthorized(access, request)
    prefix = "$WEB_COOKIE="
    any(eachsplit(HTTP.header(request, "Cookie", ""), ';')) do part
        cookie = strip(part)
        startswith(cookie, prefix) && sametoken(chopprefix(cookie, prefix), access.credential)
    end
end

function webwrite(stream, response)
    HTTP.setstatus(stream, response.status)
    foreach(header -> HTTP.setheader(stream, header), response.headers)
    HTTP.startwrite(stream)
    write(stream, response.body)
    nothing
end

function webgate(interface, access::WebAccess, handler)
    redeem = HTTP.streamhandler(request -> webredeem(access, request); max_body_bytes=ncodeunits(access.credential))
    stream -> webgate(interface, stream, access, handler, redeem)
end

function webgate(interface, stream, access, handler, redeem)
    request = stream.message
    origin = lock(invite -> invite.origin, access.invitation)
    authority = chopprefix(origin, "https://")
    source = HTTP.header(request, "Origin", "")
    upgrade = WS.isupgrade(request)
    reading = request.method == "GET" && !upgrade
    name = chopprefix(first(eachsplit(request.target, '?'; limit=2)), "/")
    if isempty(origin) || lowercase(HTTP.header(request, "Host", "")) != authority || !(source == origin || (reading && isempty(source)))
        webwrite(stream, webjson(403, (; error="A same-origin HTTPS request is required.")))
    elseif reading && (name in ("", "index", "index.html") || (haskey(WEBASSETS, name) && !endswith(name, ".jl")))
        asset = isempty(name) ? "index" : name
        webwrite(stream, webasset(asset, request; remote=true, sockets="wss://$authority", theme=webtheme(interface)))
    elseif request.method == "POST" && request.target == "/access"
        redeem(stream)
    elseif webauthorized(access, request)
        handler(stream)
    else
        webwrite(stream, webunauthorized())
    end
end
