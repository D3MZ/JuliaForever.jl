struct Inscription
    id::UUID
    after::String
    erase::Vector{String}
    text::String
    turn::String
    clock::Int
    client::UUID
    mobile::Bool
end

struct Notebook
    path::Union{Nothing,String}
    edits::Vector{Inscription}
    sizes::Dict{UUID,Int}
end

function Notebook(journal, session)
    path = journal === nothing ? nothing : storage(journal, "notebook-$(bytes2hex(sha256(session))).jsonl")
    edits = path !== nothing && isfile(path) ? [JSON.parse(line, Inscription) for line in eachline(path)] : Inscription[]
    Notebook(path, edits, Dict(edit.id => length(edit.text) for edit in edits))
end

function notebook!(interface, session)
    get!(interface.books, session) do
        Notebook(interface.service(:journal), session)
    end
end

function knownatom(book, batch, name)
    parts = split(name, ':'; limit=2)
    id = tryparse(UUID, first(parts))
    offset = tryparse(Int, get(parts, 2, ""))
    id !== nothing && offset !== nothing && 0 <= offset < get(batch, id, get(book.sizes, id, 0)) && name == "$id:$offset"
end

function appendpage!(book, edits)
    fresh = unique(edit -> edit.id, filter(edit -> !haskey(book.sizes, edit.id), edits))
    sizes = Dict{UUID,Int}()
    for edit in fresh
        (isempty(edit.after) || knownatom(book, sizes, edit.after)) && all(name -> knownatom(book, sizes, name), edit.erase) ||
            throw(ArgumentError("Unknown notebook character. Reopen the notebook before editing."))
        0 < edit.clock <= length(book.edits) + length(sizes) + 1 || throw(ArgumentError("Invalid notebook clock."))
        sizes[edit.id] = length(edit.text)
    end
    if book.path !== nothing && !isempty(fresh)
        open(book.path, "a") do io
            foreach(edit -> println(io, JSON.json(edit)), fresh)
        end
    end
    append!(book.edits, fresh)
    merge!(book.sizes, sizes)
    length(book.edits)
end

function respond(interface, ::Val{:POST}, ::Val{:notebook}, request, path)
    session = websessionid(request)
    edits = JSON.parse(String(request.body), Vector{Inscription})
    if isempty(session) || !interface.targeted.exists(Symbol(session))
        failure(400, "Choose an existing notebook.")
    elseif !all(edit -> webclient(string(edit.client)) == WEB_CLIENT[], edits)
        failure(400, "Invalid notebook edit.")
    else
        lock(interface.condition) do
            revision = appendpage!(notebook!(interface, session), edits)
            notify(interface.condition; all=true)
            webjson(200, (; revision))
        end
    end
end

function pagechanges(interface, session, since)
    lock(interface.condition) do
        edits = notebook!(interface, session).edits
        start = 0 <= since <= length(edits) ? since : 0
        (; revision=length(edits), edits=edits[start+1:end])
    end
end
