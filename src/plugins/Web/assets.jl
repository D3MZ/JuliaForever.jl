function submission(request, assets)
    type = HTTP.header(request, "Content-Type", "")
    startswith(type, "multipart/form-data") ? submission(assets, HTTP.parse_multipart_form(request)) : String(request.body)
end

submission(assets, ::Nothing) = nothing
submission(::Nothing, parts) = nothing
submission(::Nothing, ::Nothing) = nothing

function submission(assets::Assets, parts::AbstractVector)
    text = join(String(read(part.data)) for part in parts if part.name == "text" && part.filename === nothing)
    files = Asset[store(assets, basename(part.filename), read(part.data)) for part in parts if part.name == "file" && part.filename !== nothing]
    isempty(files) ? text : AttachedMessage(text, files)
end

const WORKSPACE_CSP = "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; base-uri 'none'; form-action 'none'; frame-ancestors 'self'"

function assetresponse(assets, asset)
    path = pathofasset(assets, asset)
    if isfile(path)
        inline = isimage(asset) || asset.mime == "text/html"
        mime = asset.mime == "text/html" ? "text/html; charset=utf-8" : inline ? asset.mime : "application/octet-stream"
        headers = ["Content-Type" => mime, "Cache-Control" => "private, no-store", "X-Content-Type-Options" => "nosniff",
            "Content-Disposition" => (inline ? "inline" : "attachment; filename*=UTF-8''$(HTTP.escapeuri(asset.name))"),
            "Content-Security-Policy" => WORKSPACE_CSP]
        io = open(path)
        push!(headers, "Content-Length" => string(filesize(io)))
        HTTP.Response(200, headers, HTTP.CallbackBody(bytes -> readbytes!(io, bytes), () -> close(io)))
    else
        webmissing()
    end
end

function webresponse(interface, ::Val{:GET}, ::Val{:assets}, request, path)
    assets = assetsource(interface.service(:assets))
    if assets === nothing || length(path) != 3
        webmissing()
    else
        id = tryparse(UUID, path[3])
        session = Symbol(HTTP.unescapeuri(path[2]))
        asset = id === nothing ? nothing : interface.targeted.asset(session, id)
        asset === nothing ? webmissing() : assetresponse(assets, asset)
    end
end
