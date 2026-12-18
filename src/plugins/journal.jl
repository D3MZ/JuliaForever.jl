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

const SessionTail = Lockable{JournalTail,ReentrantLock}

abstract type AbstractJournal end

struct Journal{B} <: AbstractJournal
    directory::String
    objects::ObjectStore
    tails::Lockable{Dict{Symbol,SessionTail},ReentrantLock}
    books::B
end

Journal(directory::AbstractString) = Journal(abspath(mkpath(directory)), ObjectStore(joinpath(directory, "objects")), Lockable(Dict{Symbol,SessionTail}()), costbooks())
journalpath(journal, id) = joinpath(journal.directory, bytes2hex(sha256(string(id))) * ".jls")
@nospecializeinfer (journal::AbstractJournal)(operation::Symbol, @nospecialize(value)) = journaloperation(journal, Val(operation), value)

function Base.write(stream::IO, object::Object)
    write(stream, collect(object.digest), hton(UInt64(object.bytes)))
end

Base.read(stream::IO, ::Type{Object{T}}) where T = Object{T}(ntuple(_ -> read(stream, UInt8), 32), Int(ntoh(read(stream, UInt64))))
journalentries(stream, ::Type{T}) where T = (read(stream, Object{T}) for _ in Iterators.takewhile(!eof, Iterators.repeated(stream)))

function restore!(tail::JournalTail, objects, stream::IO)
    for object in journalentries(stream, JournalRecord)
        record = read(objects, object)
        tail.previous = base(tail, objects, record, tail.head)
        tail.events = read(objects, record.events)
        tail.session = Session(tail.previous.id, extend!(tail.previous.history, tail.events))
        tail.head = object
        tail.base = record.base
    end
    tail.offset = position(stream)
    tail
end

base(tail, objects, record, ::Nothing) = Session(tail.session.id, History(read(objects, record.base)))
base(tail, objects, record, ::Object{JournalRecord}) = tail.session

function checkpoint(journal::Journal, tail::JournalTail)
    record = read(journal.objects, tail.head)
    commit = Commit(record.run, tail.previous, Tuple(tail.events))
    checkpoint(commit, record.account)
end

checkpoint(commit::Commit, ::Nothing) = commit
checkpoint(commit::Commit, account::JournalAccount) = CostCheckpoint(commit, Tuple(account.path), account.prior)

journalcheckpoint(journal, id) = journal(:load, id)

function withtail(f, journal, id, tail=JournalTail(id))
    path = journalpath(journal, id)
    mkpidlock(path * ".pid") do
        open(path, "a+") do stream
            seek(stream, tail.offset)
            eof(stream) || restore!(tail, journal.objects, stream)
            f(tail, stream)
        end
    end
end

# Readers own a snapshot. Only appenders keep a cursor and its history alive.
function appendtail!(f, journal, id)
    slot = lock(journal.tails) do tails
        get!(() -> Lockable(JournalTail(id)), tails, id)
    end
    lock(tail -> withtail(f, journal, id, tail), slot)
end

journalcheckpoint(journal::Journal, id) = withtail((tail, _) -> checkpoint(journal, tail), journal, id)

base(journal, tail, previous::Session, ::Nothing) = previous, write(journal.objects, collect(Event, previous.history))
base(journal, tail, previous::Session, ::Object{JournalRecord}) = tail.session, tail.base::Object{Vector{Event}}

@nospecializeinfer function journaloperation(journal::Journal, ::Val{:append}, @nospecialize(record))
    commit = checkpoint(record)::Commit
    run, previous = commit.run, commit.previous
    events, usage = collect(Event, commit.events), account(record)
    id = previous.id
    appendtail!(journal, id) do tail, stream
        parent, inherited = base(journal, tail, previous, tail.head)
        entry = JournalRecord(run, id, tail.head, inherited, write(journal.objects, events), usage)
        object = write(journal.objects, entry)
        write(stream, object)
        flush(stream)
        tail.head, tail.base = object, inherited
        tail.previous, tail.session = parent, appendhistory(parent, commit.events)
        tail.events = events
        tail.offset = position(stream)
    end
    record
end

journaloperation(journal::AbstractJournal, ::Val{:load}, id::Symbol) = checkpoint(journalcheckpoint(journal, id))

function journaloperation(journal::Journal, ::Val{:list}, _)
    records = (open(stream -> collect(journalentries(stream, JournalRecord)), joinpath(journal.directory, file), "r") for file in readdir(journal.directory) if occursin(r"^[0-9a-f]{64}\.jls$", file))
    Tuple(read(journal.objects, object).session for entries in records for object in Iterators.take(Iterators.reverse(entries), 1))
end

struct MemoryJournal{R,B} <: AbstractJournal
    records::R
    objects::MemoryObjects
    books::B
end

MemoryJournal() = MemoryJournal(Lockable(Dict{Symbol,Union{Commit,CostCheckpoint}}()), MemoryObjects(), costbooks())

storage(journal::Journal, file) = joinpath(journal.directory, file)
storage(::MemoryJournal, file) = nothing
stored(path, type) = path !== nothing && isfile(path) ? JSON.parse(read(path, String), type) : type()
save!(path::AbstractString, data) = atomicwrite(io -> JSON.print(io, data), path)
save!(::Nothing, data) = nothing

function journaloperation(journal::MemoryJournal, ::Val{:append}, record)
    lock(values -> setindex!(values, record, checkpoint(record).previous.id), journal.records)
    record
end

journalcheckpoint(journal::MemoryJournal, id) = lock(records -> records[id], journal.records)
journaloperation(journal::MemoryJournal, ::Val{:list}, _) = lock(values -> Tuple(keys(values)), journal.records)

@nospecializeinfer savecheckpoint(journal, @nospecialize(commit::Commit), account) = journal(:append, CostCheckpoint(commit, account.path, account.prior))
costaccount(journal, path=(uuid4(),), prior=nothing) = CostAccount(costbook(journal, first(path)), path, prior)
# A new family already shares its book through branch(account). Only reopened
# ledgers need a journal lookup.
costaccount(::Journal) = CostAccount(CostBook(), (uuid4(),))
costbook(journal::Union{Journal,MemoryJournal}, root) = lock(books -> get!(() -> CostBook(journal, root), books, root), journal.books)
CostBook(::MemoryJournal, root) = CostBook()

struct CostEntry
    path::Vector{UUID}
    amount::USD
end

ledgerpath(journal, root) = joinpath(journal.directory, string(root) * ".costs")

function CostBook(journal::Journal, root)
    book = CostBook()
    open(ledgerpath(journal, root), "a+") do stream
        seekstart(stream)
        for object in journalentries(stream, CostEntry)
            entry = read(journal.objects, object)
            charge!(book, entry.path, entry.amount)
        end
    end
    book
end

charge!(journal, account::CostAccount, ::Nothing) = account
function charge!(journal::Union{Journal,MemoryJournal}, account::CostAccount, amount::Real)
    lock(journal.books) do _
        record!(journal, account.path, amount)
        charge!(account.book, account.path, amount)
    end
    account
end

record!(::MemoryJournal, path, amount) = nothing
function record!(journal::Journal, path, amount)
    object = write(journal.objects, CostEntry(collect(path), amount))
    open(stream -> write(stream, object), ledgerpath(journal, first(path)), "a")
end

costaccount(journal, record::CostCheckpoint, prices) = costaccount(journal, record.path, record.prior)
costaccount(journal, record::Commit, prices) = costaccount(journal, (uuid4(),), recordedcost(prices, restore(record).history))

component(::Type{Journal}, options) = Journal(options.directory)
componenttitle(::Type{Journal}) = "Session history"
