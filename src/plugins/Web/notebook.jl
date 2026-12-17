struct Passage
    text::String
    edits::Vector{Inscription}
end

pagechanges(interface, session, since) = pagechanges(interface.notebook, interface.service(:journal), session, since)

webanchor(request) = HTTP.unescapeuri(HTTP.header(request, "X-JF-Anchor", ""))

function anchor!(interface, session, request, run)
    after = webanchor(request)
    if !isempty(after)
        client = UUID(HTTP.header(request, "X-JF-Client"))
        anchor!(interface.notebook, interface.service(:journal), session, client, after, run)
    end
end

function inscribe!(result, interface, session, edits)
    if !interface.targeted.exists(Symbol(session)) || !all(edit -> webclient(string(edit.client)) == WEB_CLIENT[], edits)
        HTTP.Response(403)
    else
        result(inscribe!(interface.notebook, interface.service(:journal), session, edits))
    end
end

struct NotebookBatch
    edits::Vector{Inscription}
    revisions::Dict{String,String}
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

function notebook(interface, selected)
    state, chat, page, cursor = lock(interface.condition) do
        state = hoststate(interface.targeted.host)
        chat = state.sessions[isempty(selected) ? state.active : Symbol(selected)]
        state, chat, pagechanges(interface, string(chat.id), 0), interface.feed.sequence
    end
    rows = entries(state, chat)
    composer = (; webcomposer(state.agent)..., interactions=interactions(state.agent.plugins))
    (; active=string(chat.id), entries=rows, cursor, instance=string(interface.instance), page..., composer..., commands=webcommands(composer))
end

function respond(interface, ::Val{:POST}, ::Val{:caret}, request, path)
    client = UUID(HTTP.header(request, "X-JF-Client"))
    session = websessionid(request)
    caret = JSON.parse(String(request.body), Union{Nothing,String})
    mark = isnothing(caret) ? nothing : Mark(HTTP.unescapeuri(HTTP.header(request, "X-JF-Anchor", caret)), caret)
    move!(interface.notebook, client, session, mark, interface.settings.caret_seconds)
    webjson(200, (;))
end
