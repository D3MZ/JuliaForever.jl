using Serialization: serialize, deserialize

struct Journal
    directory::String
    guards::Base.Lockable{Dict{Symbol,ReentrantLock},ReentrantLock}
end

Journal(directory::AbstractString) = Journal(mkpath(directory), Base.Lockable(Dict{Symbol,ReentrantLock}()))
(journal::Journal)(operation::Symbol, value) = journaloperation(journal, Val(operation), value)
journalguard(journal::Journal, id::Symbol) = lock(guards -> get!(ReentrantLock, guards, id), journal.guards)

function withjournal(f, journal, id, mode)
    lock(journalguard(journal, id)) do
        open(f, joinpath(journal.directory, string(id) * ".jls"), mode)
    end
end

lastcheckpoint(stream) = last(map(deserialize, Iterators.takewhile(!eof, Iterators.repeated(stream))))
journaloperation(journal::Journal, ::Val{:append}, commit::Commit) = withjournal(io -> serialize(io, commit), journal, commit.previous.id, "a")
journaloperation(journal::Journal, ::Val{:load}, id::Symbol) = withjournal(lastcheckpoint, journal, id, "r")

journaloperation(journal::Journal, ::Val{:list}, _) = Tuple(Symbol(first(splitext(file))) for file in readdir(journal.directory) if endswith(file, ".jls"))

struct MemoryJournal
    records::Base.Lockable{Dict{Symbol,Tuple},ReentrantLock}
end

MemoryJournal() = MemoryJournal(Base.Lockable(Dict{Symbol,Tuple}()))
(journal::MemoryJournal)(operation::Symbol, value) = memoryoperation(journal.records, Val(operation), value)

function memoryoperation(records, ::Val{:append}, commit::Commit)
    lock(records) do values
        id = commit.previous.id
        values[id] = (get(values, id, ())..., commit)
    end
end

memoryoperation(records, ::Val{:load}, id::Symbol) = lock(values -> last(values[id]), records)
memoryoperation(records, ::Val{:list}, _) = lock(values -> Tuple(keys(values)), records)
