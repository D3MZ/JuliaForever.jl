struct Mark{T}
    anchor::T
    caret::T
end

Base.map(f, mark::Mark) = Mark(f(mark.anchor), f(mark.caret))

struct Caret
    session::String
    mark::Mark{String}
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
        marks = (id => caret.mark for (id, caret) in presence.clients if caret.session == session)
        carets = Dict(id => mark.caret for (id, mark) in marks)
        selections = Dict(id => mark.anchor for (id, mark) in marks if mark.anchor != mark.caret)
        (; carets, selections, presence=current)
    end
end

function move!(notebook, client, session, mark, lifetime)
    lock(notebook.condition) do
        presence = notebook.presence
        previous = get(presence.clients, client, nothing)
        moved = if isnothing(mark)
            delete!(presence.clients, client)
            !isnothing(previous)
        else
            presence.clients[client] = Caret(session, mark, epoch() + lifetime)
            isnothing(previous) || previous.session != session || previous.mark !== mark
        end
        if moved
            if !isnothing(previous) && (isnothing(mark) || previous.session != session)
                viewing = any(caret -> caret.session == previous.session, values(presence.clients))
                book = get(notebook.books, previous.session, nothing)
                if !viewing && !isnothing(book) && !isnothing(book.path)
                    delete!(notebook.books, previous.session)
                end
            end
            presence.revision += 1
            notify(notebook.condition; all=true)
        end
    end
end
