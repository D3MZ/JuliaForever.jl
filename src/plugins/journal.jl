struct CostCheckpoint{C<:Commit,P,T}
    commit::C
    path::P
    prior::T
end

checkpoint(commit::Commit) = commit
checkpoint(record::CostCheckpoint) = record.commit
costbooks() = Lockable(Dict{UUID,CostBook{USD}}())

struct JournalAccount
    path::Vector{UUID}
    prior::Union{Nothing,USD}
end

account(record::CostCheckpoint) = JournalAccount(collect(record.path), record.prior)
account(::Commit) = nothing

struct JournalRecord
    run::Symbol
    session::Symbol
    parent::Union{Nothing,Object{JournalRecord}}
    base::Object{Vector{Event}}
    events::Object{Vector{Event}}
    account::Union{Nothing,JournalAccount}
end

mutable struct JournalTail
    head::Union{Nothing,Object{JournalRecord}}
    base::Union{Nothing,Object{Vector{Event}}}
    previous::Session
    session::Session
    events::Vector{Event}
    offset::Int64
end

JournalTail(id) = JournalTail(nothing, nothing, Session(id), Session(id), Event[], 0)

struct JournalConflict <: Exception
    session::Symbol
end

Base.showerror(io::IO, error::JournalConflict) = print(io, "Session history changed before commit: ", error.session)

const JournalGuard = Lockable{JournalTail,ReentrantLock}

struct Journal{B}
    directory::String
    objects::ObjectStore
    guards::Lockable{Dict{Symbol,JournalGuard},ReentrantLock}
    books::B
end

Journal(directory::AbstractString) = Journal(abspath(mkpath(directory)), ObjectStore(joinpath(directory, "objects")), Lockable(Dict{Symbol,JournalGuard}()), costbooks())
journalpath(journal, id) = joinpath(journal.directory, bytes2hex(sha256(string(id))) * ".jls")
@nospecializeinfer (journal::Journal)(operation::Symbol, @nospecialize(value)) = journaloperation(journal, Val(operation), value)

function Base.write(stream::IO, object::Object)
    write(stream, collect(object.digest), hton(UInt64(object.bytes)))
end

Base.read(stream::IO, ::Type{Object{T}}) where T = Object{T}(ntuple(_ -> read(stream, UInt8), 32), Int(ntoh(read(stream, UInt64))))
journalentries(stream, ::Type{T}) where T = (read(stream, Object{T}) for _ in Iterators.takewhile(!eof, Iterators.repeated(stream)))

function Base.read(journal::Journal, stream::IO, id::Symbol)
    seekstart(stream)
    tail = JournalTail(id)
    history = Event[]
    for object in journalentries(stream, JournalRecord)
        restore!(tail, journal.objects, object, read(journal.objects, object), history)
    end
    tail.previous = Session(id, Tuple(Iterators.take(history, length(history) - length(tail.events))))
    tail.session = Session(id, Tuple(history))
    tail.offset = position(stream)
    tail
end

function journalguard(journal, id)
    lock(journal.guards) do guards
        get!(guards, id) do
            open(stream -> Lockable(read(journal, stream, id)), journalpath(journal, id), "a+")
        end
    end
end

restore!(history::Vector{Event}, objects, record::JournalRecord, ::Nothing) = append!(history, read(objects, record.base))
restore!(history::Vector{Event}, objects, record::JournalRecord, ::Object{JournalRecord}) = history

function restore!(tail::JournalTail, objects, object, record::JournalRecord, history)
    record.session == tail.session.id && record.parent == tail.head || throw(JournalConflict(tail.session.id))
    restore!(history, objects, record, tail.head)
    tail.events = read(objects, record.events)
    append!(history, tail.events)
    tail.head = object
    tail.base = record.base
    tail
end

function checkpoint(journal::Journal, tail::JournalTail)
    record = read(journal.objects, tail.head)
    commit = Commit(record.run, tail.previous, Tuple(tail.events))
    checkpoint(commit, record.account)
end

checkpoint(commit::Commit, ::Nothing) = commit
checkpoint(commit::Commit, account::JournalAccount) = CostCheckpoint(commit, Tuple(account.path), account.prior)

journalcheckpoint(journal, id) = journal(:load, id)

function journalcheckpoint(journal::Journal, id)
    lock(journalguard(journal, id)) do tail
        filesize(journalpath(journal, id)) == tail.offset || throw(JournalConflict(id))
        checkpoint(journal, tail)
    end
end

base(journal, tail, previous::Session, ::Nothing) = write(journal.objects, collect(Event, previous.history))

function base(journal, tail, previous::Session, ::Object{JournalRecord})
    tail.session === previous || throw(JournalConflict(previous.id))
    tail.base::Object{Vector{Event}}
end

@nospecializeinfer function journaloperation(journal::Journal, ::Val{:append}, @nospecialize(record))
    commit = checkpoint(record)::Commit
    run, previous, session = commit.run, commit.previous, restore(commit)
    events, usage = collect(Event, commit.events), account(record)
    id = previous.id
    lock(journalguard(journal, id)) do tail
        open(journalpath(journal, id), "a") do stream
            position(seekend(stream)) == tail.offset || throw(JournalConflict(id))
            inherited = base(journal, tail, previous, tail.head)
            entry = JournalRecord(run, id, tail.head, inherited, write(journal.objects, events), usage)
            object = write(journal.objects, entry)
            write(stream, object)
            flush(stream)
            tail.head, tail.base = object, inherited
            tail.previous, tail.session = previous, session
            tail.events = events
            tail.offset = position(stream)
        end
    end
    record
end

journaloperation(journal::Journal, ::Val{:load}, id::Symbol) = checkpoint(journalcheckpoint(journal, id))

function journaloperation(journal::Journal, ::Val{:list}, _)
    records = (open(stream -> collect(journalentries(stream, JournalRecord)), joinpath(journal.directory, file), "r") for file in readdir(journal.directory) if endswith(file, ".jls"))
    Tuple(read(journal.objects, object).session for entries in records for object in Iterators.take(Iterators.reverse(entries), 1))
end

struct MemoryJournal{R,B}
    records::R
    objects::MemoryObjects
    books::B
end

MemoryJournal() = MemoryJournal(Lockable(Dict{Symbol,Union{Commit,CostCheckpoint}}()), MemoryObjects(), costbooks())
(journal::MemoryJournal)(operation::Symbol, value) = memoryoperation(journal.records, Val(operation), value)

function memoryoperation(records, ::Val{:append}, record)
    lock(values -> setindex!(values, record, checkpoint(record).previous.id), records)
    record
end

journalcheckpoint(journal::MemoryJournal, id) = lock(records -> records[id], journal.records)
memoryoperation(records, ::Val{:load}, id::Symbol) = lock(values -> checkpoint(values[id]), records)
memoryoperation(records, ::Val{:list}, _) = lock(values -> Tuple(keys(values)), records)

@nospecializeinfer savecheckpoint(journal, @nospecialize(commit::Commit), account) = journal(:append, CostCheckpoint(commit, account.path, account.prior))
costaccount(journal, path=(uuid4(),), prior=nothing) = CostAccount(costbook(journal, first(path)), path, prior)
costbook(journal::MemoryJournal, root) = lock(books -> get!(CostBook, books, root), journal.books)

struct CostEntry
    path::Vector{UUID}
    amount::USD
end

ledgerpath(journal, root) = joinpath(journal.directory, string(root) * ".costs")

function costbook(journal::Journal, root)
    lock(journal.books) do books
        get!(books, root) do
            book = CostBook()
            open(ledgerpath(journal, root), "a+") do stream
                seekstart(stream)
                for object in journalentries(stream, CostEntry)
                    entry = read(journal.objects, object)
                    charge!(book, Tuple(entry.path), entry.amount)
                end
            end
            book
        end
    end
end

charge!(journal, account::CostAccount, ::Nothing) = account

function charge!(journal::MemoryJournal, account::CostAccount, amount::Real)
    charge!(account.book, account.path, amount)
    account
end

function charge!(journal::Journal, account::CostAccount, amount::Real)
    root = first(account.path)
    lock(journal.books) do _
        object = write(journal.objects, CostEntry(collect(account.path), amount))
        open(stream -> write(stream, object), ledgerpath(journal, root), "a")
        charge!(account.book, account.path, amount)
    end
    account
end

function restoreaccount!(ref, journal, record::CostCheckpoint, prices)
    ref[] = costaccount(journal, record.path, record.prior)
    ref[]
end

function restoreaccount!(ref, journal, record::Commit, prices)
    ref[] = costaccount(journal, (uuid4(),), recordedcost(prices, restore(record).history))
    ref[]
end

component(::Type{Journal}, options) = Journal(options.directory)
componenttitle(::Type{Journal}) = "Session history"
