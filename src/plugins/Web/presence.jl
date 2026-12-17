struct Caret
    session::String
    anchor::String
    expires::Int
end

# Cursor movement wakes the view subscription without growing the journal or event feed.
mutable struct Presence
    const clients::Dict{UUID,Caret}
    revision::Int
end
Presence() = Presence(Dict{UUID,Caret}(), 0)

function expire!(presence::Presence)
    clients = presence.clients
    previous = length(clients)
    now = epoch()
    filter!(pair -> last(pair).expires > now, clients)
    presence.revision += length(clients) != previous
end

function cursors!(presence, session, waiting, revision)
    current = expire!(presence)
    if waiting && current == revision
        (;)
    else
        carets = Dict(id => caret.anchor for (id, caret) in presence.clients if caret.session == session)
        (; carets, presence=current)
    end
end

function respond(interface, ::Val{:POST}, ::Val{:caret}, request, path)
    client = UUID(HTTP.header(request, "X-JF-Client"))
    session = websessionid(request)
    anchor = JSON.parse(String(request.body), Union{Nothing,String})
    lock(interface.condition) do
        presence = interface.presence
        previous = get(presence.clients, client, nothing)
        moved = if isnothing(anchor)
            delete!(presence.clients, client)
            !isnothing(previous)
        else
            presence.clients[client] = Caret(session, anchor, epoch() + interface.settings.caret_seconds)
            isnothing(previous) || previous.session != session || previous.anchor != anchor
        end
        if moved
            presence.revision += 1
            notify(interface.condition; all=true)
        end
    end
    webjson(200, (;))
end
