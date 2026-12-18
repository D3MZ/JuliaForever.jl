include("presence.jl")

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

struct Manuscript
    path::Union{Nothing,String}
    edits::Vector{Inscription}
    ids::Set{UUID}
end

notebookpath(journal, session) = storage(journal, "notebook-$(bytes2hex(sha256(session))).jsonl")
function Manuscript(journal, session)
    path = journal === nothing ? nothing : notebookpath(journal, session)
    edits = path !== nothing && isfile(path) ? [JSON.parse(line, Inscription) for line in eachline(path)] : Inscription[]
    Manuscript(path, edits, Set(edit.id for edit in edits))
end

struct Notebook
    books::Dict{String,Manuscript}
    presence::Presence
    condition::Threads.Condition
end

Notebook() = Notebook(Dict{String,Manuscript}(), Presence(), Threads.Condition())
component(::Type{Notebook}, options) = Notebook()
dependencies(::Type{Notebook}) = (:journal,)

function changed!(notebook::Notebook, session, revision, presence)
    edits = haskey(notebook.books, session) && length(notebook.books[session].edits) != revision
    edits || !isnothing(presence) && expire!(notebook.presence) != presence
end

function cursors!(notebook::Notebook, session, waiting, revision)
    lock(notebook.condition) do
        cursors!(notebook.presence, session, waiting, revision)
    end
end

function manuscript!(notebook, journal, session)
    get!(notebook.books, session) do
        Manuscript(journal, session)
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

function inscribe!(notebook::Notebook, journal, session, edits)
    lock(notebook.condition) do
        book = manuscript!(notebook, journal, session)
        revision = appendpage!(book, edits)
        notify(notebook.condition; all=true)
        revision
    end
end

function anchor!(notebook::Notebook, journal, session, client, after, run)
    lock(notebook.condition) do
        book = manuscript!(notebook, journal, session)
        edit = Inscription(uuid4(), after, String[], "", "before:$run", length(book.edits) + 1, client, false, nothing)
        appendpage!(book, (edit,))
        notify(notebook.condition; all=true)
    end
end

function pagechanges(notebook::Notebook, journal, session, since)
    lock(notebook.condition) do
        book = manuscript!(notebook, journal, session)
        edits = book.edits
        (; revision=length(edits), edits=edits[since+1:end])
    end
end

include("threads.jl")
include("document.jl")
include("selection.jl")
include("edits.jl")
include("client.jl")
