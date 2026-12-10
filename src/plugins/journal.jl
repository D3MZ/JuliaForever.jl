using Serialization: serialize, deserialize

struct CostCheckpoint{C<:Commit,T}
    commit::C
    path::Tuple{Vararg{UUID}}
    prior::T
end

checkpoint(commit::Commit) = commit
checkpoint(record::CostCheckpoint) = record.commit
costbooks() = Base.Lockable(Dict{UUID,CostBook{USD}}())

struct Journal{B}
    directory::String
    guards::Base.Lockable{Dict{Symbol,ReentrantLock},ReentrantLock}
    books::B
end

Journal(directory::AbstractString) = Journal(mkpath(directory), Base.Lockable(Dict{Symbol,ReentrantLock}()), costbooks())
(journal::Journal)(operation::Symbol, value) = journaloperation(journal, Val(operation), value)
journalguard(journal::Journal, id::Symbol) = lock(guards -> get!(ReentrantLock, guards, id), journal.guards)
journalpath(journal::Journal, id) = joinpath(journal.directory, string(id) * ".jls")

function withjournal(f, journal, id, mode)
    lock(journalguard(journal, id)) do
        open(f, journalpath(journal, id), mode)
    end
end

journalentries(stream) = Iterators.map(deserialize, Iterators.takewhile(!eof, Iterators.repeated(stream)))
lastcheckpoint(stream) = foldl((_, record) -> record, journalentries(stream))
journalcheckpoint(journal, id) = journal(:load, id)
journalcheckpoint(journal::Journal, id) = withjournal(lastcheckpoint, journal, id, "r")
journaloperation(journal::Journal, ::Val{:append}, record) = withjournal(io -> serialize(io, record), journal, checkpoint(record).previous.id, "a")
journaloperation(journal::Journal, ::Val{:load}, id::Symbol) = checkpoint(journalcheckpoint(journal, id))

journaloperation(journal::Journal, ::Val{:list}, _) = Tuple(Symbol(first(splitext(file))) for file in readdir(journal.directory) if endswith(file, ".jls"))

struct MemoryJournal{R,B}
    records::R
    books::B
end

MemoryJournal() = MemoryJournal(Base.Lockable(Dict{Symbol,Union{Commit,CostCheckpoint}}()), costbooks())
(journal::MemoryJournal)(operation::Symbol, value) = memoryoperation(journal.records, Val(operation), value)

function memoryoperation(records, ::Val{:append}, record)
    lock(values -> setindex!(values, record, checkpoint(record).previous.id), records)
    nothing
end

journalcheckpoint(journal::MemoryJournal, id) = lock(records -> records[id], journal.records)
memoryoperation(records, ::Val{:load}, id::Symbol) = lock(values -> checkpoint(values[id]), records)
memoryoperation(records, ::Val{:list}, _) = lock(values -> Tuple(keys(values)), records)

savecheckpoint(journal, commit, account) = journal(:append, commit)
savecheckpoint(journal::Union{Journal,MemoryJournal}, commit, account) = journal(:append, CostCheckpoint(commit, account.path, account.prior))

costaccount(journal, path=(uuid4(),), prior=nothing) = CostAccount(costbook(journal, first(path)), path, prior)
costbook(journal, root) = CostBook()
costbook(journal::MemoryJournal, root) = lock(books -> get!(CostBook, books, root), journal.books)

# One receipt per paid commit. Each UUID on the path gets that amount once.
ledgerpath(journal, root) = joinpath(journal.directory, string(root) * ".costs")
function costbook(journal::Journal, root)
    lock(journal.books) do books
        get!(books, root) do
            book = CostBook()
            path = ledgerpath(journal, root)
            if isfile(path)
                open(path) do stream
                    for (ancestry, amount) in journalentries(stream)
                        charge!(book, ancestry, amount)
                    end
                end
            end
            book
        end
    end
end

charge!(journal, account::CostAccount, ::Nothing) = nothing
charge!(journal, account::CostAccount, amount::Real) = charge!(account.book, account.path, amount)
function charge!(journal::Journal, account::CostAccount, amount::Real)
    root = first(account.path)
    lock(journalguard(journal, Symbol(string(root)))) do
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
