struct Journal
    directory::String
    guards::Base.Lockable{Dict{Symbol,ReentrantLock},ReentrantLock}
end

Journal(directory::AbstractString) = Journal(mkpath(directory), Base.Lockable(Dict{Symbol,ReentrantLock}()))
(journal::Journal)(operation::Symbol, value) = journaloperation(journal, Val(operation), value)
journalguard(journal::Journal, id::Symbol) = lock(guards -> get!(ReentrantLock, guards, id), journal.guards)

function journaloperation(journal::Journal, ::Val{:append}, commit::Commit)
    lock(journalguard(journal, commit.previous.id)) do
        open(joinpath(journal.directory, string(commit.previous.id) * ".jls"), "a") do stream
            serialize(stream, commit)
        end
    end
end

function journaloperation(journal::Journal, ::Val{:load}, id::Symbol)
    lock(journalguard(journal, id)) do
        open(joinpath(journal.directory, string(id) * ".jls")) do stream
            last(map(deserialize, Iterators.takewhile(stream -> !eof(stream), Iterators.repeated(stream))))
        end
    end
end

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

function lognotice(notice::Notice)
    @info "agent" session=notice.session run=notice.run event=notice.kind
end

struct Skill
    name::String
    path::String
    content::String
end

skillpaths(roots) = Tuple(joinpath(folder, "SKILL.md") for root in roots for (folder, _, names) in walkdir(root) if "SKILL.md" ∈ names)
discoverskills(roots) = map(path -> Skill(basename(dirname(path)), path, read(path, String)), skillpaths(roots))
loadskills(request) = Tuple(skill for skill in discoverskills(request.roots) if skill.name ∈ request.selected)

symbolkeys(value::AbstractDict) = (; (Symbol(key) => symbolkeys(entry) for (key, entry) in value)...)
symbolkeys(value::AbstractVector) = Tuple(symbolkeys.(value))
symbolkeys(value) = value
readconfig(path::AbstractString) = symbolkeys(TOML.parsefile(path))
configuration(request) = configuration(configuration(request.defaults, request.profile), request.overrides)
configuration(previous, proposed) = proposed
configuration(previous::NamedTuple, proposed::NamedTuple) = merge(previous, (; (name => configuration(get(previous, name, nothing), value) for (name, value) in pairs(proposed))...))
