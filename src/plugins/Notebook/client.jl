mutable struct NotebookClient{J}
    const notebook::Notebook
    const journal::J
    const id::UUID
    const writers::Dict{Symbol,Writer}
    const heartbeat::Int
    const lifetime::Int
    const peers::Dict{UUID,Mark{Address}}
    presence::Int
    sent::Union{Nothing,Mark{Letter}}
    renew::Int
end

function NotebookClient(notebook, journal, settings)
    NotebookClient(notebook, journal, uuid4(), Dict{Symbol,Writer}(), settings.heartbeat_seconds, settings.caret_seconds,
        Dict{UUID,Mark{Address}}(), 0, nothing, 0)
end

function writer!(entries, client::NotebookClient, session)
    get!(client.writers, session) do
        changes = pagechanges(client.notebook, client.journal, string(session), 0)
        Writer(client.id, session, entries(changes.edits), changes)
    end
end

function publish!(client::NotebookClient, writer, host)
    if !isempty(writer.pending)
        inscribe!(client.notebook, client.journal, writer.session, writer.pending)
        empty!(writer.pending)
        for (turn, text) in writer.revisions
            revise!(hoststate(host), Symbol(writer.session), turn, text)
        end
        empty!(writer.revisions)
    end
end

function sync!(entries, client::NotebookClient, writer, refresh)
    notebook = client.notebook
    now = epoch()
    mark = Mark(writer.anchor, writer.caret)
    if client.sent !== mark || now >= client.renew
        move!(notebook, client.id, writer.session, map(letter -> string(letter.address), mark), client.lifetime)
        client.sent = mark
        client.renew = now + client.heartbeat
    end
    edits = lock(notebook.condition) do
        presence = notebook.presence
        if client.presence != expire!(presence)
            empty!(client.peers)
            for (id, caret) in presence.clients
                if id != client.id && caret.session == writer.session
                    client.peers[id] = map(id -> parse(Address, id), caret.mark)
                end
            end
            client.presence = presence.revision
        end
        log = manuscript!(notebook, client.journal, writer.session).edits
        if length(log) != writer.revision
            batch = log[writer.revision+1:end]
            writer.revision = length(log)
            filter!(edit -> !haskey(writer.page, edit), batch)
        end
    end
    if refresh || !isnothing(edits) && !isempty(edits)
        batch = something(edits, ())
        fresh = refresh || any(edit -> requiresentry(writer.page, edit), batch)
        mergepage!(writer.page, fresh ? entries(batch) : (), batch)
        writer.anchor = visible(writer.page, writer.anchor)
        writer.caret = visible(writer.page, writer.caret)
    end
    writer
end

function requiresentry(page, edit)
    missing(id) = startswith(id, "message-") && !haskey(page.insertions, parse(Address, id).run)
    missing(edit.after) || any(missing, edit.erase)
end

Base.close(client::NotebookClient) = move!(client.notebook, client.id, "", nothing, client.lifetime)
