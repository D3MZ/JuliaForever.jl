struct CostCheckpoint{C<:Commit,T}
    commit::C
    path::Tuple{Vararg{UUID}}
    prior::T
end

checkpoint(commit::Commit) = commit
checkpoint(record::CostCheckpoint) = record.commit
costbooks() = Dict{UUID,CostBook{USD}}()

struct Journal
    directory::String
    books::Mailbox{Dict{UUID,CostBook{USD}}}
end

Journal(directory::AbstractString) = Journal(mkpath(directory), Mailbox(costbooks()))
(journal::Journal)(operation::Symbol, value) = request(_ -> journaloperation(journal, Val(operation), value), journal.books)
journalpath(journal::Journal, id) = joinpath(journal.directory, string(id) * ".jls")

journalentries(stream) = Iterators.map(deserialize, Iterators.takewhile(!eof, Iterators.repeated(stream)))
lastcheckpoint(stream) = foldl((_, record) -> record, journalentries(stream))
journalcheckpoint(journal, id) = journal(:load, id)
journaloperation(journal::Journal, ::Val{:checkpoint}, id) = open(lastcheckpoint, journalpath(journal, id), "r")
journaloperation(journal::Journal, ::Val{:append}, record) = open(io -> serialize(io, record), journalpath(journal, checkpoint(record).previous.id), "a")
journaloperation(journal, ::Val{:load}, id::Symbol) = checkpoint(journaloperation(journal, Val(:checkpoint), id))

journaloperation(journal::Journal, ::Val{:list}, _) = Tuple(Symbol(first(splitext(file))) for file in readdir(journal.directory) if endswith(file, ".jls"))

const MemoryJournal = Mailbox{<:NamedTuple{(:records, :books)}}
MemoryJournal() = Mailbox((; records=Dict{Symbol,Union{Commit,CostCheckpoint}}(), books=costbooks()))
(journal::MemoryJournal)(operation::Symbol, value) = request(state -> journaloperation(state, Val(operation), value), journal)

function journaloperation(state::NamedTuple, ::Val{:append}, record)
    state.records[checkpoint(record).previous.id] = record
    nothing
end

journalcheckpoint(journal::Union{Journal,MemoryJournal}, id) = journal(:checkpoint, id)
journaloperation(state::NamedTuple, ::Val{:checkpoint}, id) = state.records[id]
journaloperation(state::NamedTuple, ::Val{:list}, _) = Tuple(keys(state.records))

savecheckpoint(journal, commit, account) = journal(:append, commit)
savecheckpoint(journal::Union{Journal,MemoryJournal}, commit, account) = journal(:append, CostCheckpoint(commit, account.path, account.prior))

costaccount(journal, path=(uuid4(),), prior=nothing) = CostAccount(costbook(journal, first(path)), path, prior)
costbook(journal, root) = CostBook()
costbook(journal::MemoryJournal, root) = request(state -> get!(CostBook, state.books, root), journal)

# One receipt per paid commit. Each UUID on the path gets that amount once.
ledgerpath(journal, root) = joinpath(journal.directory, string(root) * ".costs")
function costbook(journal::Journal, root)
    request(journal.books) do books
        get!(books, root) do
            path = ledgerpath(journal, root)
            isfile(path) ? open(stream -> CostBook(journalentries(stream)), path) : CostBook()
        end
    end
end

charge!(journal, account::CostAccount, ::Nothing) = nothing
charge!(journal, account::CostAccount, amount::Real) = charge!(account.book, account.path, amount)
function charge!(journal::Journal, account::CostAccount, amount::Real)
    root = first(account.path)
    request(journal.books) do _
        open(io -> serialize(io, (account.path, amount)), ledgerpath(journal, root), "a")
        charge!(account.book, account.path, amount)
    end
end

# Bare checkpoints predate ancestry; keep their session-local estimate.
function restoreaccount!(ref, journal, record::Commit, prices)
    isassigned(ref) || (ref[] = costaccount(journal, (uuid4(),), recordedcost(prices, restore(record).history)))
    nothing
end

function restoreaccount!(ref, journal, record::CostCheckpoint, prices)
    ref[] = costaccount(journal, record.path, record.prior)
    nothing
end

builtin!(:journal, options -> Journal(options.directory); name="Session history", description="Commit and restore conversation history.", category="Core")
