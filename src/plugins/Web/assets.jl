function submission(request, assets)
    type = HTTP.header(request, "Content-Type", "")
    startswith(type, "multipart/form-data") ? submission(assets, HTTP.parse_multipart_form(request)) : String(request.body)
end

function submission(assets::Assets, parts::AbstractVector)
    text = join(String(read(part.data)) for part in parts if part.name == "text" && part.filename === nothing)
    files = Asset[store(assets, part) for part in parts if part.name == "file" && part.filename !== nothing]
    isempty(files) ? text : AttachedMessage(text, files)
end

function mediatype(mime)
    family = first(eachsplit(mime, '/'))
    family in ("image", "audio", "video") ? family : first(eachsplit(mime, ';'))
end

function store(assets::Assets, part::HTTP.Multipart)
    bytes = read(part.data)
    mime = mediatype(part.contenttype) in ("image", "audio", "video") ? part.contenttype : assetmime(bytes)
    store(assets, basename(part.filename), mime, bytes)
end

const WORKSPACE_CSP = "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; base-uri 'none'; form-action 'none'; frame-ancestors 'self'"

function assetresponse(request, assets, asset)
    kind = mediatype(asset.mime)
    inline = !endswith(request.target, "?download") && kind in ("image", "audio", "video", "text/html", "application/pdf")
    disposition = (inline ? "inline" : "attachment") * "; filename*=UTF-8''$(HTTP.escapeuri(asset.name))"
    mime = kind == "text/html" ? "text/html; charset=utf-8" : asset.mime
    policy = kind == "application/pdf" ? "default-src 'none'; frame-ancestors 'self'" : WORKSPACE_CSP
    response = if kind == "text/html" && !inline
        HTTP.Response(200, String(chopprefix(String(read(assets, asset)), WEBASSETS["frame.html"].content)))
    else
        HTTP.servefile(request, pathofasset(assets, asset))
    end
    for header in webheaders(mime, "private, no-store", "Content-Disposition" => disposition, "Content-Security-Policy" => policy)
        HTTP.setheader(response, header)
    end
    response
end

respond(interface, ::Val{:HEAD}, route::Val{:assets}, request, path) = respond(interface, Val(:GET), route, request, path)

function respond(interface, ::Val{:GET}, ::Val{:assets}, request, path)
    assets = assetsource(interface.service(:assets))
    if assets === nothing || length(path) != 3
        webmissing()
    else
        id = UUID(path[3])
        session = Symbol(HTTP.unescapeuri(path[2]))
        asset = interface.targeted.asset(session, id)
        asset === nothing ? webmissing() : assetresponse(request, assets, asset)
    end
end
