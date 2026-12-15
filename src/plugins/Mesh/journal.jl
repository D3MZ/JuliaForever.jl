struct MeshJournal{J,N,A,O}
    localjournal::J
    node::N
    assets::A
    objects::O
    origins::IdDict{Session,String}
    books::Dict{UUID,CostBook{USD}}
end

MeshJournal(journal, node, assets) = MeshJournal(journal, node, assets, journal.objects, IdDict{Session,String}(), Dict{UUID,CostBook{USD}}())
MeshJournal(journal::MeshJournal, node, assets) = journal.node === node ? journal : MeshJournal(journal.localjournal, node, assets)
(journal::MeshJournal)(operation::Symbol, value) = meshjournal(journal, Val(operation), value)
meshkey(id::Union{Symbol,AbstractString}) = "session/" * string(id)
storage(journal::MeshJournal, file) = storage(journal.localjournal, file)
meshassets(journal::MeshJournal) = meshassets(journal.assets)

function Session(journal::MeshJournal, id::Symbol)
    Fabric.access(journal.node) do _
        heads = Fabric.heads(journal.node.store, meshkey(id))
        isempty(heads) ? Session(id) : Session(id, meshcheckpoint!(journal, id, heads))
    end
end

meshnormalize(value) = value
meshnormalize(value::AbstractVector) = meshnormalize.(value)
meshnormalize(value::AbstractDict) = meshnormalize(Val(Symbol(get(value, "type", ""))), value)
meshnormalize(::Val, value::AbstractDict) = Dict(key => meshnormalize(entry) for (key, entry) in value)
meshnormalize(::Val{:ShellOutput}, value::AbstractDict) = meshnormalize(value, value["log"])
meshnormalize(value::AbstractDict, ::Nothing) = value
function meshnormalize(value::AbstractDict, log::AbstractDict)
    address = "sha256:" * log["digest"]
    Dict("type" => "ShellOutput", "text" => replace(value["text"], value["path"] => address), "path" => address,
        "exitcode" => value["exitcode"], "signal" => value["signal"], "log" => Dict("digest" => log["digest"]))
end

meshfingerprint(value) = Fabric.digest(Fabric.bytes(meshnormalize(value)))
meshcommit(payload) = meshcommit(Val(Symbol(payload["type"])), payload)
meshcommit(::Val{:Commit}, payload) = payload
meshcommit(::Val{:CostCheckpoint}, payload) = payload["fields"]["commit"]

function meshrestored(payload)
    commit = meshcommit(payload)["fields"]
    previous = commit["previous"]["fields"]
    events = [previous["history"]["values"]; commit["events"]["values"]]
    Dict("schema" => 1, "type" => "Session", "fields" => Dict("id" => previous["id"], "history" => Dict("type" => "Tuple", "values" => events)))
end

function meshenvelope(journal, record)
    payload = meshvalue(record; assets=journal)
    Dict("schema" => 1, "kind" => "session", "record" => payload,
        "previous" => meshfingerprint(meshcommit(payload)["fields"]["previous"]), "session" => meshfingerprint(meshrestored(payload)))
end

struct MeshCheckpoint
    version::String
    previous::String
    session::String
    fingerprint::String
    record::String
end

function MeshCheckpoint(journal, version::Fabric.Version)
    payload = JSON.parse(String(read(journal.node.store, version.value)))
    payload["schema"] isa Integer && !(payload["schema"] isa Bool) && payload["schema"] == 1 && payload["kind"] == "session" || throw(ArgumentError("Unsupported mesh journal envelope."))
    encoded = payload["record"]
    previous = meshfingerprint(meshcommit(encoded)["fields"]["previous"])
    session = meshfingerprint(meshrestored(encoded))
    previous == payload["previous"] && session == payload["session"] || throw(ArgumentError("Mesh checkpoint identity mismatch."))
    id = meshvalue(Val(:decode), meshrestored(encoded)["fields"]["id"])
    id isa Symbol && meshkey(id) == version.key || throw(ArgumentError("Mesh checkpoint belongs to another session."))
    MeshCheckpoint(version.id, previous, session, meshfingerprint(encoded), Fabric.canonical(encoded))
end

function meshentries(journal, id)
    [MeshCheckpoint(journal, version) for version in Fabric.entries(journal.node.store, meshkey(id))]
end

function meshancestors(store, ids)
    ancestors = Set{String}()
    pending = collect(ids)
    for id in pending, parent in Fabric.version(store, id).parents
        if parent ∉ ancestors
            push!(ancestors, parent)
            push!(pending, parent)
        end
    end
    ancestors
end

function meshmaximal(journal, entries)
    superseded = meshancestors(journal.node.store, (entry.version for entry in entries))
    filter(entry -> entry.version ∉ superseded, entries)
end

function remember!(journal::MeshJournal, session::Session, version::String)
    journal.origins[session] = version
    session
end

function meshparents(journal, previous, entries, fingerprint)
    candidates = meshmaximal(journal, filter(entry -> entry.session == fingerprint, entries))
    if haskey(journal.origins, previous)
        origin = journal.origins[previous]
        only(filter(entry -> entry.version == origin, entries)).session == fingerprint || throw(ArgumentError("A committed session was mutated after its checkpoint."))
        [origin]
    elseif isempty(candidates) && (isempty(entries) || isempty(previous.history))
        String[]
    elseif length(candidates) == 1
        [only(candidates).version]
    else
        throw(ArgumentError("Session $(previous.id) has no unique known predecessor; load or explicitly resolve its mesh history before appending."))
    end
end

function meshjournal(journal, ::Val{:append}, record)
    commit = checkpoint(record)
    payload = meshenvelope(journal, record)
    Fabric.access(journal.node) do _
        meshseed!(journal, record)
        entries = meshentries(journal, commit.previous.id)
        identical = meshmaximal(journal, filter(entry -> entry.fingerprint == meshfingerprint(payload["record"]), entries))
        id = if isempty(identical)
            parents = meshparents(journal, commit.previous, entries, payload["previous"])
            Fabric.commit!(journal.node.store, meshkey(commit.previous.id), Fabric.bytes(payload); parents, author=journal.node.id).id
        elseif length(identical) == 1
            only(identical).version
        else
            throw(ArgumentError("Equivalent session checkpoints have conflicting origins; resolve the named versions explicitly."))
        end
        remember!(journal, restore(commit), id)
    end
    record
end

function meshrestore!(journal, entry::MeshCheckpoint)
    record = meshvalue(Val(:decode), JSON.parse(entry.record); assets=journal)
    remember!(journal, restore(checkpoint(record)), entry.version)
    record
end

function meshcheckpoint!(journal, id, records)
    length(records) == 1 || throw(ArgumentError("Session $id has $(length(records)) causal heads; resolve its named mesh versions before resuming."))
    meshrestore!(journal, MeshCheckpoint(journal, only(records)))
end

function journalcheckpoint(journal::MeshJournal, id)
    Fabric.access(journal.node) do _
        meshcheckpoint!(journal, id, Fabric.heads(journal.node.store, meshkey(id)))
    end
end

function meshadopt!(journal::MeshJournal, session::Session)
    fingerprint = meshfingerprint(meshsession(session; assets=journal))
    Fabric.access(journal.node) do _
        records = meshmaximal(journal, filter(entry -> entry.session == fingerprint, meshentries(journal, session.id)))
        length(records) == 1 || throw(ArgumentError("Completed session $(session.id) has $(length(records)) matching mesh checkpoints; reconcile its history before adoption."))
        record = meshrestore!(journal, only(records))
        remember!(journal, session, only(records).version)
        record
    end
end

function meshconflicts(journal::MeshJournal, id)
    Fabric.access(journal.node) do _
        [Dict("version" => entry.version, "previous" => entry.previous, "session" => entry.session, "record" => JSON.parse(entry.record))
            for entry in (MeshCheckpoint(journal, version) for version in Fabric.heads(journal.node.store, meshkey(id)))]
    end
end

function meshresolve!(journal::MeshJournal, id, selected::AbstractString, parents::AbstractVector{<:AbstractString})
    selected in parents || throw(ArgumentError("The selected session version must be among the explicitly named parents."))
    Fabric.access(journal.node) do _
        source = Fabric.version(journal.node.store, selected)
        source.key == meshkey(id) || throw(ArgumentError("The selected checkpoint belongs to another session."))
        MeshCheckpoint(journal, source)
        payload = JSON.parse(String(read(journal.node.store, source.value)))
        version = Fabric.commit!(journal.node.store, meshkey(id), Fabric.bytes(payload); parents, author=journal.node.id)
        record = meshrestore!(journal, MeshCheckpoint(journal, version))
        Dict("version" => version.id, "session" => string(checkpoint(record).previous.id), "parents" => version.parents)
    end
end

meshjournal(journal, ::Val{:load}, id) = checkpoint(journalcheckpoint(journal, id))
meshjournal(journal, ::Val{:list}, _) = Fabric.access(_ -> Tuple(Symbol(chopprefix(key, "session/")) for key in keys(journal.node.store) if startswith(key, "session/")), journal.node)
meshseed!(journal, ::Commit) = journal
meshseed!(journal, record::CostCheckpoint) = meshseed!(journal, first(record.path))

function meshseed!(journal, root::UUID)
    key = "costbase/" * string(root)
    known = Fabric.readmemory(journal.node.store, key)
    legacy = lock(copy, costbook(journal.localjournal, root).totals)
    if !isempty(legacy)
        data = Fabric.bytes(meshvalue(legacy))
        if isempty(known)
            Fabric.commit!(journal.node.store, key, data; parents=String[], author=journal.node.id)
        else
            all(value -> value.bytes == data, known) || throw(ArgumentError("Conflicting legacy cost baselines for $root."))
        end
    end
    journal
end

function meshcosts(journal, root)
    totals = Dict{UUID,USD}()
    baseline = Fabric.readmemory(journal.node.store, "costbase/" * string(root))
    values = unique(value.bytes for value in baseline)
    length(values) <= 1 || throw(ArgumentError("Conflicting mesh cost baselines for $root."))
    for bytes in values
        merge!(totals, meshvalue(Val(:decode), JSON.parse(String(copy(bytes)))))
    end
    prefix = "cost/" * string(root) * "/"
    for key in keys(journal.node.store)
        if startswith(key, prefix)
            records = Fabric.readmemory(journal.node.store, key)
            length(records) == 1 || throw(ArgumentError("Conflicting mesh cost counter $key."))
            data = JSON.parse(String(only(records).bytes))
            amount = meshvalue(Val(:decode), data["total"])
            amount isa Real && isfinite(amount) || throw(ArgumentError("Invalid mesh cost total."))
            first(data["path"]) == string(root) && allunique(data["path"]) || throw(ArgumentError("Invalid mesh cost ancestry."))
            for ancestor in data["path"]
                id = UUID(ancestor)
                totals[id] = get(totals, id, zero(USD)) + amount
            end
        end
    end
    totals
end

function meshbook!(journal, root)
    book = get!(CostBook, journal.books, root)
    totals = meshcosts(journal, root)
    lock(book.totals) do current
        empty!(current)
        merge!(current, totals)
    end
    book
end

function costbook(journal::MeshJournal, root)
    Fabric.access(journal.node) do _
        meshseed!(journal, root)
        meshbook!(journal, root)
    end
end

function charge!(journal::MeshJournal, account::CostAccount, amount::Real)
    isfinite(amount) || throw(ArgumentError("Mesh charges must be finite."))
    root = first(account.path)
    Fabric.access(journal.node) do _
        meshseed!(journal, root)
        key = "cost/$(root)/$(journal.node.id)/$(last(account.path))"
        records = Fabric.readmemory(journal.node.store, key)
        length(records) <= 1 || throw(ArgumentError("Conflicting mesh cost counter $key."))
        prior = sum((meshvalue(Val(:decode), JSON.parse(String(value.bytes))["total"]) for value in records); init=zero(amount))
        payload = Dict("path" => string.(account.path), "total" => meshvalue(prior + amount))
        Fabric.commit!(journal.node.store, key, Fabric.bytes(payload); author=journal.node.id)
        book = meshbook!(journal, root)
        account.book === book || lock(account.book.totals) do totals
            empty!(totals)
            merge!(totals, lock(copy, book.totals))
        end
    end
    account
end
