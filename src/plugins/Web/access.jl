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
    invitation::Mailbox{WebInvitation}
    credential::String
end

websecret() = base64url(rand(RandomDevice(), UInt8, 24))
WebAccess() = WebAccess(Mailbox(WebInvitation("", "")), websecret())

function weblink(access::WebAccess)
    request(access.invitation) do invite
        isempty(invite.token) ? nothing : WebLink(invite.origin, "$(invite.origin)/#access=$(invite.token)")
    end
end

function issue!(access::WebAccess)
    request(access.invitation) do invite
        !isempty(invite.origin) && isempty(invite.token) && (invite.token = websecret())
    end
    nothing
end

function publish!(access::WebAccess, origin)
    request(access.invitation) do invite
        invite.origin = something(origin, "")
        invite.token = origin === nothing ? "" : websecret()
    end
    nothing
end

const WEB_COOKIE = "__Host-jf"

sametoken(a, b) = ncodeunits(a) == ncodeunits(b) && iszero(mapreduce(xor, |, codeunits(a), codeunits(b); init=0x00))
webunauthorized() = webjson(401, (; error="Open a fresh HTTPS link from jf."))

function webredeem(access, message)
    allowed = request(access.invitation) do invite
        allowed = !isempty(invite.token) && sametoken(String(message.body), invite.token)
        allowed && (invite.token = "")
        allowed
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
    origin = request(invite -> invite.origin, access.invitation)
    message = stream.message
    authority = chopprefix(origin, "https://")
    source = HTTP.header(message, "Origin", "")
    upgrade = WS.isupgrade(message)
    reading = message.method == "GET" && !upgrade
    name = chopprefix(first(eachsplit(message.target, '?'; limit=2)), "/")
    if isempty(origin) || lowercase(HTTP.header(message, "Host", "")) != authority || !(source == origin || (reading && isempty(source)))
        webwrite(stream, webjson(403, (; error="A same-origin HTTPS request is required.")))
    elseif reading && (name in ("", "index", "index.html") || (haskey(WEBASSETS, name) && !endswith(name, ".jl")))
        asset = isempty(name) ? "index" : name
        webwrite(stream, webasset(asset, message; remote=true, sockets="wss://$authority", theme=webtheme(interface)))
    elseif message.method == "POST" && message.target == "/access"
        redeem(stream)
    elseif webauthorized(access, message)
        handler(stream)
    else
        webwrite(stream, webunauthorized())
    end
end
