struct Inscription
    id::UUID
    after::String
    erase::Vector{String}
    text::String
    turn::String
    clock::Int
    client::UUID
    mobile::Bool
    restore::Union{Nothing,UUID}
end

struct Passage
    text::String
    edits::Vector{Inscription}
end

struct Notebook
    path::Union{Nothing,String}
    edits::Vector{Inscription}
    ids::Set{UUID}
end

function Notebook(journal, session)
    path = journal === nothing ? nothing : storage(journal, "notebook-$(bytes2hex(sha256(session))).jsonl")
    edits = path !== nothing && isfile(path) ? [JSON.parse(line, Inscription) for line in eachline(path)] : Inscription[]
    Notebook(path, edits, Set(edit.id for edit in edits))
end

function notebook!(interface, session)
    get!(interface.books, session) do
        Notebook(interface.service(:journal), session)
    end
end

function appendpage!(book, edits)
    fresh = unique(edit -> edit.id, filter(edit -> edit.id ∉ book.ids, edits))
    if book.path !== nothing && !isempty(fresh)
        open(book.path, "a") do io
            foreach(edit -> println(io, JSON.json(edit)), fresh)
        end
    end
    append!(book.edits, fresh)
    union!(book.ids, (edit.id for edit in fresh))
    length(book.edits)
end

webanchor(request) = HTTP.unescapeuri(HTTP.header(request, "X-JF-Anchor", ""))

function anchor!(interface, session, request, run)
    after = webanchor(request)
    if !isempty(after)
        lock(interface.condition) do
            book = notebook!(interface, session)
            client = UUID(HTTP.header(request, "X-JF-Client", ""))
            edit = Inscription(uuid4(), after, String[], "", "before:$run", length(book.edits) + 1, client, false, nothing)
            appendpage!(book, (edit,))
            notify(interface.condition; all=true)
        end
    end
end

function inscribe!(result, interface, session, edits)
    if !interface.targeted.exists(Symbol(session)) || !all(edit -> webclient(string(edit.client)) == WEB_CLIENT[], edits)
        HTTP.Response(403)
    else
        revision = lock(interface.condition) do
            count = appendpage!(notebook!(interface, session), edits)
            notify(interface.condition; all=true)
            count
        end
        result(revision)
    end
end

struct NotebookBatch
    edits::Vector{Inscription}
    revisions::Dict{String,String}
end

function revise!(state, chat, turn, text)
    session = Symbol(first(eachsplit(turn, ':')))
    for handle in pending(state, session)
        if owner(state, session) === chat && handle.id === Symbol(turn)
            put!(handle, PromptRevision(:revision, UserMessage(text)))
        end
    end
end

function respond(interface, ::Val{:POST}, ::Val{:notebook}, request, path)
    batch = JSON.parse(String(request.body), NotebookBatch)
    chat = websessionid(request)
    inscribe!(interface, chat, batch.edits) do revision
        for (turn, text) in batch.revisions
            revise!(hoststate(interface.targeted.host), Symbol(chat), turn, text)
        end
        webjson(200, (; revision))
    end
end

webmessage(::PromptRevision, index, session) = nothing

struct NotebookEntry
    id::String
    turn::String
    agent::Bool
    text::String
end

function entries!(entries, session, threads=(); inherited=nothing)
    id = string(session.id)
    passages(id, session.history, something(inherited, 0)) do event, index, turn
        @nospecialize event
        if (isnothing(inherited) || turn != id) && event isa Union{UserMessage,FinalResponse,ToolRequests}
            text = event isa ToolRequests ? event.content : eventtext(event)
            isempty(text) || push!(entries, NotebookEntry("message-$id-$index", turn, !isprompt(event), text))
        end
    end
    for thread in threads
        entries!(entries, thread.events.source, thread.threads; thread.inherited)
    end
    entries
end

function notebook(interface, selected)
    state, chat, page, cursor = lock(interface.condition) do
        state = hoststate(interface.targeted.host)
        chat = state.sessions[isempty(selected) ? state.active : Symbol(selected)]
        state, chat, pagechanges(interface, string(chat.id), 0), interface.feed.sequence
    end
    entries = entries!(NotebookEntry[], visible(chat))
    for message in messages(state, chat)
        entries!(entries, message, webthreads(state, message, nothing))
    end
    composer = (; webcomposer(state.agent)..., interactions=interactions(state.agent.plugins))
    (; active=string(chat.id), entries, cursor, instance=string(interface.instance), page..., composer..., commands=webcommands(composer))
end

function pagechanges(interface, session, since)
    lock(interface.condition) do
        book = notebook!(interface, session)
        edits = book.edits
        (; revision=length(edits), edits=edits[since+1:end])
    end
end
