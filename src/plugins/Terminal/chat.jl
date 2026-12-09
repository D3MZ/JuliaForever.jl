struct TerminalChat
    owners::Dict{Symbol,Symbol}
    turns::Dict{Symbol,Vector{Symbol}}
end

TerminalChat(id::Symbol) = TerminalChat(Dict{Symbol,Symbol}(), Dict(id => Symbol[]))
terminalowner(submit, id) = id
terminalowner(callback::Base.Fix1{typeof(submit),H}, id) where {H<:Host} = owner(callback.x, id)
terminalowner(chat::TerminalChat, notice::Notice) = get(chat.owners, notice.session, notice.chat)
terminalids(model) = collect(keys(model.chat.turns))
terminalturns(chat, id) = get(chat.turns, id, ())
terminalslots(chat, id) = Iterators.flatten(((id,), terminalturns(chat, id)))

function register!(model, chat, id)
    turns = get!(Vector{Symbol}, model.chat.turns, chat)
    if chat !== id && !haskey(model.chat.owners, id)
        model.chat.owners[id] = chat
        push!(turns, id)
        get!(() -> terminalview(Session(chat)), model.views, chat)
        empty!(model.transcript.layouts)
    end
    nothing
end

function rememberchat!(model, chat, previous, snapshot)
    if chat !== snapshot.session
        root = model.views[chat]
        running = get(root, :running, 0) + !isempty(snapshot.pending) - !isempty(previous.pending)
        lastreply = isempty(snapshot.lastreply) ? root.lastreply : snapshot.lastreply
        model.views[chat] = merge(root, (; snapshot.status, lastreply, running))
    end
    nothing
end

function terminalstatus(model, snapshot)
    active = get(snapshot, :running, 0)
    active > 1 ? "$active running" : (active == 1 ? "Running" : queuestatus(snapshot))
end

function latestview(model, snapshot)
    turns = terminalturns(model.chat, snapshot.session)
    isempty(turns) ? snapshot : model.views[last(turns)]
end
