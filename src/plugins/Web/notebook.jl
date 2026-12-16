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

function respond(interface, ::Val{:POST}, ::Val{:notebook}, request, path)
    edits = JSON.parse(String(request.body), Vector{Inscription})
    inscribe!(interface, websessionid(request), edits) do revision
        webjson(200, (; revision))
    end
end

function pagechanges(interface, session, since)
    lock(interface.condition) do
        book = notebook!(interface, session)
        edits = book.edits
        (; revision=length(edits), edits=edits[since+1:end])
    end
end
