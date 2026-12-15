struct Cursor
    epoch::String
    sequence::Int
    function Cursor(epoch, sequence)
        sequence >= 0 || throw(ArgumentError("Progress sequence must be nonnegative."))
        new(String(epoch), Int(sequence))
    end
end

Cursor() = Cursor("", 0)

struct ProgressEvent
    sequence::Int
    kind::String
    text::String
end

mutable struct Progress
    epoch::String
    sequence::Int
    dropped::Int
    events::Vector{ProgressEvent}
    bytes::Int
    updated::UInt64
end

Progress() = Progress(string(uuid4()), 0, 0, ProgressEvent[], 0, time_ns())

struct Batch
    id::String
    owner::String
    cursor::Cursor
    events::Vector{ProgressEvent}
    dropped::Int
    known::Bool
end

wire(cursor::Cursor) = Dict("epoch" => cursor.epoch, "sequence" => cursor.sequence)
wire(event::ProgressEvent) = Dict("sequence" => event.sequence, "kind" => event.kind, "text" => event.text)
wire(batch::Batch) = Dict("id" => batch.id, "owner" => batch.owner, "cursor" => wire(batch.cursor), "events" => wire.(batch.events), "dropped" => batch.dropped, "known" => batch.known)
Cursor(value::AbstractDict) = Cursor(value["epoch"], value["sequence"])

function Batch(value::AbstractDict)
    events = ProgressEvent[ProgressEvent(Int(event["sequence"]), String(event["kind"]), String(event["text"])) for event in value["events"]]
    Batch(checkedhash(value["id"]), String(value["owner"]), Cursor(value["cursor"]), events, Int(value["dropped"]), Bool(value["known"]))
end

function batch(id, owner, history::Progress, cursor)
    after = cursor.epoch == history.epoch ? cursor.sequence : 0
    events = filter(event -> event.sequence > after, history.events)
    Batch(id, owner, Cursor(history.epoch, history.sequence), events, max(0, history.dropped - after), true)
end

function batchbytes(id, owner, history::Progress)
    envelope = Batch(id, owner, Cursor(history.epoch, history.sequence), ProgressEvent[], history.dropped, true)
    history.bytes + max(0, length(history.events) - 1) + ncodeunits(canonical(wire(envelope)))
end

function discard!(history::Progress)
    event = popfirst!(history.events)
    history.dropped = event.sequence
    history.bytes -= ncodeunits(canonical(wire(event)))
    history
end

function publish!(node, id, kind, text)
    checkedhash(id)
    access(node) do state
        history = get!(Progress, state.progress, String(id))
        history.sequence += 1
        history.updated = time_ns()
        event = ProgressEvent(history.sequence, String(kind), String(text))
        push!(history.events, event)
        history.bytes += ncodeunits(canonical(wire(event)))
        for _ in Iterators.takewhile(_ -> !isempty(history.events) && batchbytes(id, node.id, history) > node.settings.max_body_bytes, Iterators.repeated(history))
            discard!(history)
        end
        for _ in Iterators.takewhile(_ -> sum(value.bytes for value in values(state.progress); init=0) > node.settings.max_body_bytes, Iterators.repeated(state))
            oldest = first(sort!([value for value in values(state.progress) if !isempty(value.events)]; by=value -> value.updated))
            discard!(oldest)
        end
        Cursor(history.epoch, history.sequence)
    end
end

function progress(node, id, cursor=Cursor())
    checkedhash(id)
    access(node) do state
        haskey(state.progress, id) ? batch(String(id), node.id, state.progress[id], cursor) : Batch(String(id), node.id, cursor, ProgressEvent[], 0, false)
    end
end

function progress!(node, id, cursor=Cursor())
    checkedhash(id)
    try
        work = Work(JSON.parse(String(only(records(node, "task/" * id)).bytes)))
        if work.owner == node.id
            progress(node, id, cursor)
        else
            address = access(state -> state.peers[work.owner].endpoint, node)
            Batch(JSON.parse(String(request(node, address, "POST", "/progress", bytes(Dict("id" => id, "cursor" => wire(cursor)))))))
        end
    catch error
        access(state -> state.failures["progress/" * id] = sprint(showerror, error), node)
        Batch(String(id), "", cursor, ProgressEvent[], 0, false)
    end
end

function prune!(node, state)
    age = node.settings.freshness_seconds * 1_000_000_000
    filter!(entry -> haskey(state.active, first(entry)) || time_ns() - last(entry).updated <= age, state.progress)
    state
end
