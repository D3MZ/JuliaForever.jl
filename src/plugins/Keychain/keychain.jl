struct Connection
    name::String
    method::String
    url::String
end

struct Keychain
    path::String
end
Keychain() = Keychain(joinpath(dirname(apppreferences()), "connections.json"))
component(::Type{Keychain}, options) = Keychain()
connections(keychain::Keychain) = stored(keychain.path, Dict{String,Connection})
connections(service) = Dict{String,Connection}()

@kwdef struct Connect <: Arguments
    name::Union{Nothing,String} = nothing
    body::Union{Nothing,String} = nothing
end
componenttools(::Type{Keychain}) = capabilities(
    Capability(:keychain, :connection, "Omit name to list saved operations. Use name for an approved HTTPS operation, optionally body as JSON for POST/PUT/PATCH. The user approves each exact request. Returns HTTP status only, never credentials or response content.", Connect),
)

function destination(connection)
    (; name, method, url) = connection
    uri = HTTP.URI(url)
    occursin(r"^[\w.-]+$", name) && method in ("GET", "POST", "PUT", "PATCH", "DELETE") &&
        uri.scheme == "https" && !isempty(uri.host) && isempty(uri.userinfo) && isempty(uri.query) && isempty(uri.fragment) &&
        all(isascii, url) && !occursin(r"[\s\\]", url) && string(uri) == url
end

# Changing even one part of a saved operation selects a different Keychain item.
function security(connection, command)
    digest = bytes2hex(sha256(JSON.json(connection)))
    `/usr/bin/security $command -a $(connection.name) -s JuliaForever.$digest`
end

function appcommand(::Val{:keychain}, arguments)
    store = Keychain()
    entries = connections(store)
    if !Sys.isapple()
        appprint("This Keychain provider requires macOS.", stderr, 2)
    elseif length(arguments) == 4 && first(arguments) == "add"
        _, name, method, url = arguments
        item = Connection(name, uppercase(method), url)
        if haskey(entries, name) || !destination(item)
            appprint("Choose a new name, HTTP method and fixed HTTPS URL without credentials, query or fragment.", stderr, 2)
        else
            # No default trusted application; macOS mediates access even from a local shell.
            run(`$(security(item, "add-generic-password")) -l "JF: $name" -T "" -w`)
            entries[name] = item
            save!(store.path, entries)
            appprint("Saved $name.")
        end
    elseif length(arguments) == 2 && first(arguments) == "remove" && haskey(entries, last(arguments))
        item = pop!(entries, last(arguments))
        run(security(item, "delete-generic-password"))
        save!(store.path, entries)
        appprint("Removed $(item.name).")
    else
        appprint("jf keychain add NAME METHOD HTTPS_URL | jf keychain remove NAME", stderr, 2)
    end
end

function (store::Keychain)(request)
    (; name, body) = request.arguments
    entries = connections(store)
    item = get(entries, something(name, ""), nothing)
    if name === nothing
        (; connections=Tuple((; item.name, item.method, item.url) for item in values(entries)))
    elseif item === nothing || !destination(item) || !Sys.isapple()
        (; error="Choose a saved macOS Keychain operation.")
    elseif body !== nothing && !(item.method in ("POST", "PUT", "PATCH"))
        (; error="Only POST, PUT or PATCH accepts a JSON body.")
    else
        payload = body === nothing ? nothing : JSON.json(JSON.parse(body))
        prompt = "Keychain · $(item.name)\n$(item.method) $(item.url)\n$(something(payload, ""))"
        if permission(CONVERSATION[], request.run, prompt)
            sendcredential(item, payload, request.run.agent.settings.keychain.timeout_seconds)
        else
            (; error="Connection use denied.")
        end
    end
end

function sendcredential(item, body, timeout)
    # The secret is never an argv, environment, callback, object store or HTTP log value.
    reader = `$(security(item, "find-generic-password")) -w`
    secret = read(pipeline(ignorestatus(reader); stderr=devnull))
    try
        !isempty(secret) && last(secret) == UInt8('\n') && pop!(secret)
        if isempty(secret) || !all(byte -> 0x21 <= byte <= 0x7e, secret)
            (; error="Keychain access failed or token is invalid.")
        else
            payload = body === nothing ? String[] : ["--json", body]
            command = `/usr/bin/curl -q --silent --globoff --proto =https --noproxy '*' --max-time $timeout --request $(item.method) --header @- $payload --output /dev/null --write-out '%{http_code}' --url $(item.url)`
            input = IOBuffer()
            write(input, "Authorization: Bearer ", secret, '\n')
            headers = take!(input)
            try
                status = read(pipeline(ignorestatus(setenv(command, String[])); stdin=IOBuffer(headers), stderr=devnull), String)
                occursin(r"^[1-5]\d\d$", status) ? (; status=parse(Int, status)) : (; error="HTTPS operation failed.")
            finally
                fill!(headers, 0)
            end
        end
    finally
        fill!(secret, 0)
    end
end

function dispatchcommand(host, selected, ::Val{:connections}, _)
    entries = connections(get(pluginprofile(host.registry).plugins, :keychain, nothing))
    join(["jf keychain add NAME METHOD HTTPS_URL · jf keychain remove NAME"; ["$(item.name) · $(item.method) $(item.url)" for item in values(entries)]], '\n')
end
