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

struct Notebook
    path::Union{Nothing,String}
    edits::Vector{Inscription}
    sizes::Dict{String,Int}
end

function Notebook(journal, session)
    path = journal === nothing ? nothing : storage(journal, "notebook-$(bytes2hex(sha256(session))).jsonl")
    edits = path !== nothing && isfile(path) ? [JSON.parse(line, Inscription) for line in eachline(path)] : Inscription[]
    Notebook(path, edits, Dict(string(edit.id) => length(edit.text) for edit in edits))
end

function notebook!(interface, session)
    get!(interface.books, session) do
        Notebook(interface.service(:journal), session)
    end
end

function knownatom(book, batch, name)
    parts = rsplit(name, ':'; limit=2)
    source = first(parts)
    offset = tryparse(Int, get(parts, 2, ""))
    size = get(batch, source, get(book.sizes, source, 0))
    offset !== nothing && 0 <= offset < size && name == "$source:$offset"
end

function appendpage!(book, edits)
    fresh = unique(edit -> edit.id, filter(edit -> !haskey(book.sizes, string(edit.id)), edits))
    sizes = Dict{String,Int}()
    for edit in fresh
        (isempty(edit.after) || knownatom(book, sizes, edit.after)) && all(name -> knownatom(book, sizes, name), edit.erase) ||
            throw(ArgumentError("Unknown notebook character. Reopen the notebook before editing."))
        if !isnothing(edit.restore)
            source = string(edit.restore)
            previous = haskey(sizes, source) ? fresh : book.edits
            any(prior -> prior.id == edit.restore && !isempty(prior.erase), previous) ||
                throw(ArgumentError("Unknown notebook deletion."))
        end
        0 < edit.clock <= length(book.edits) + length(sizes) + 1 || throw(ArgumentError("Invalid notebook clock."))
        sizes[string(edit.id)] = length(edit.text)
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

webanchor(request) = HTTP.unescapeuri(HTTP.header(request, "X-JF-Anchor", ""))

function hasanchor(interface, session, request)
    after = webanchor(request)
    isempty(after) || (!isempty(session) && !isempty(WEB_CLIENT[]) && lock(interface.condition) do
        book = notebook!(interface, session)
        knownatom(book, book.sizes, after)
    end)
end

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

function pagechanges(interface, session, since, entries=nothing)
    lock(interface.condition) do
        book = notebook!(interface, session)
        isnothing(entries) || merge!(book.sizes, entries)
        edits = book.edits
        start = 0 <= since <= length(edits) ? since : 0
        (; revision=length(edits), edits=edits[start+1:end])
    end
end
