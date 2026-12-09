function webkeychain(interface, session)
    keychain = interface.service(:keychain)
    if interface.keychain_code !== nothing && keychainavailable(keychain)
        publicrequest.(pending(keychain, session))
    end
end

function webcredentialinput(payload, choice)
    choice == "deny" && return CredentialInput(:deny)
    name = get(payload, "name", "")
    formtext(name) || return nothing
    choice == "saved" && return CredentialInput(:saved, strip(name))
    account, secret = get(payload, "account", ""), get(payload, "secret", "")
    choice == "enter" && secret isa AbstractString || return nothing
    credentialinput(name, account, Vector{UInt8}(codeunits(secret)), get(payload, "duration", ""), get(payload, "minutes", nothing))
end

function webresponse(interface, ::Val{:POST}, ::Val{:keychain}, request, path)
    keychain, code = interface.service(:keychain), interface.keychain_code
    length(path) == 2 && code !== nothing && keychainavailable(keychain) || return webmissing()
    origin, authority = HTTP.header(request, "Origin", ""), HTTP.header(request, "Host", "")
    supplied = tryparse(UUID, HTTP.header(request, "X-JuliaForever-Keychain", ""))
    if supplied != code || origin ∉ ("http://$authority", "https://$authority") || HTTP.header(request, "Content-Type", "") != "application/json"
        return webjson(403, (; error="Open the link printed by jf web to approve passwords in this tab."))
    end
    request.body isa HTTP.BytesBody || return webjson(400, (; error="Invalid keychain request."))
    bytes = copy(request.body)
    try
        payload = JSON.parse(bytes)
        payload isa AbstractDict || return webjson(400, (; error="Invalid keychain request."))
        if path[2] == "forget"
            name = get(payload, "name", "")
            return webjson(200, (; message=forget(keychain, name)))
        end
        session = websessionid(request)
        id = tryparse(UUID, path[2])
        id !== nothing && !isempty(session) || return webmissing()
        approval = webcredentialinput(payload, get(payload, "choice", ""))
        approval === nothing && return webjson(400, (; error="Enter a password or secret and choose a duration."))
        answer!(keychain, Symbol(session), id, approval) ? webjson(202, (; message="Decision sent.")) :
            webjson(409, (; error="That keychain request is no longer pending."))
    catch error
        error isa InterruptException && rethrow()
        webjson(400, (; error="The keychain request could not be processed."))
    finally
        fill!(bytes, 0x00)
    end
end
