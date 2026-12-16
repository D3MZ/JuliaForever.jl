struct MeshJournal{J,N,A,O} <: AbstractJournal
    localjournal::J
    node::N
    assets::A
    objects::O
    origins::IdDict{Session,String}
    books::Dict{UUID,CostBook{USD}}
end

MeshJournal(journal, node, assets) = MeshJournal(journal, node, assets, journal.objects, IdDict{Session,String}(), Dict{UUID,CostBook{USD}}())
MeshJournal(journal::MeshJournal, node, assets) = journal.node === node ? journal : MeshJournal(journal.localjournal, node, assets)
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
    encoded = payload["record"]
    restored = meshrestored(encoded)
    previous = meshfingerprint(meshcommit(encoded)["fields"]["previous"])
    session = meshfingerprint(restored)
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
        [only(entry.version for entry in entries if entry.version == origin && entry.session == fingerprint)]
    elseif isempty(candidates) && (isempty(entries) || isempty(previous.history))
        String[]
    else
        [only(candidates).version]
    end
end

function journaloperation(journal::MeshJournal, ::Val{:append}, record)
    commit = checkpoint(record)
    payload = meshenvelope(journal, record)
    Fabric.access(journal.node) do _
        meshseed!(journal, record)
        entries = meshentries(journal, commit.previous.id)
        identical = meshmaximal(journal, filter(entry -> entry.fingerprint == meshfingerprint(payload["record"]), entries))
        id = if isempty(identical)
            parents = meshparents(journal, commit.previous, entries, payload["previous"])
            Fabric.commit!(journal.node.store, meshkey(commit.previous.id), Fabric.bytes(payload); parents, author=journal.node.id).id
        else
            only(identical).version
        end
        remember!(journal, restore(commit), id)
    end
    record
end

function meshrestore!(journal, entry::MeshCheckpoint)
    record = meshdecode(JSON.parse(entry.record); assets=journal)
    remember!(journal, restore(checkpoint(record)), entry.version)
    record
end

function meshcheckpoint!(journal, id, records)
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
    Fabric.access(journal.node) do _
        source = only(record for record in Fabric.entries(journal.node.store, meshkey(id)) if record.id == selected && record.id in parents)
        payload = JSON.parse(String(read(journal.node.store, source.value)))
        version = Fabric.commit!(journal.node.store, meshkey(id), Fabric.bytes(payload); parents, author=journal.node.id)
        record = meshrestore!(journal, MeshCheckpoint(journal, version))
        Dict("version" => version.id, "session" => string(checkpoint(record).previous.id), "parents" => version.parents)
    end
end

journaloperation(journal::MeshJournal, ::Val{:list}, _) = Fabric.access(_ -> Tuple(Symbol(chopprefix(key, "session/")) for key in keys(journal.node.store) if startswith(key, "session/")), journal.node)
meshseed!(journal, ::Commit) = journal
meshseed!(journal, record::CostCheckpoint) = meshseed!(journal, first(record.path))

function meshseed!(journal, root::UUID)
    key = "costbase/" * string(root)
    known = Fabric.readmemory(journal.node.store, key)
    legacy = lock(copy, costbook(journal.localjournal, root).totals)
    if isempty(known) && !isempty(legacy)
        Fabric.commit!(journal.node.store, key, Fabric.bytes(meshvalue(legacy)); parents=String[], author=journal.node.id)
    end
    journal
end

function meshcounter(store, key, root)
    records = Fabric.readmemory(store, key)
    map(records) do record
        data = JSON.parse(String(record.bytes))
        amount = meshdecode(data["total"])
        path = UUID.(data["path"])
        CostEntry(path, amount)
    end
end

function meshbook!(journal, root)
    store = journal.node.store
    baseline = unique(value.bytes for value in Fabric.readmemory(store, "costbase/$root"))
    totals = Dict{UUID,USD}()
    isempty(baseline) || merge!(totals, meshdecode(JSON.parse(String(only(baseline)))))
    prefix = "cost/$root/"
    for key in Iterators.filter(startswith(prefix), keys(store))
        entry = only(meshcounter(store, key, root))
        charge!(totals, entry.path, entry.amount)
    end
    refresh!(get!(CostBook, journal.books, root), totals)
end

function refresh!(book::CostBook, totals)
    lock(book.totals) do current
        merge!(empty!(current), totals)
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
    root = first(account.path)
    Fabric.access(journal.node) do _
        meshseed!(journal, root)
        key = "cost/$(root)/$(journal.node.id)/$(last(account.path))"
        entries = meshcounter(journal.node.store, key, root)
        prior = isempty(entries) ? zero(amount) : only(entries).amount
        payload = Dict("path" => string.(account.path), "total" => meshvalue(prior + amount))
        Fabric.commit!(journal.node.store, key, Fabric.bytes(payload); author=journal.node.id)
        book = meshbook!(journal, root)
        account.book === book || refresh!(account.book, lock(copy, book.totals))
    end
    account
end
