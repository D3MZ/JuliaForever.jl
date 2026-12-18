isprompt(event::Event) = event isa UserMessage
isprompt(event::JSONEvent) = event.type == "UserMessage"
isanswer(event::Event) = event isa FinalResponse
isanswer(event::JSONEvent) = event.type == "FinalResponse"

# The editor and the rich timeline must address the same journal characters.
@nospecializeinfer function passages(visit, id, @nospecialize(history), inherited=0)
    turn = id
    prompts = 0
    for index in 1:length(history)
        event = history[index]
        if event isa Followup
            turn = id
        elseif isprompt(event)
            prompts += 1
            index > inherited + 1 && (turn = turnid(id, prompts))
        end
        index > inherited && visit(event, index, turn)
    end
    turn
end

function revise!(state, chat, turn, text)
    session = Symbol(first(eachsplit(turn, ':')))
    for handle in pending(state, session)
        if owner(state, session) === chat && handle.id === Symbol(turn)
            put!(handle, PromptRevision(:revision, UserMessage(text)))
        end
    end
end

struct NotebookEntry
    id::String
    turn::String
    agent::Bool
    text::String
end

function entries!(entries, session, inherited=nothing)
    id = string(session.id)
    passages(id, session.history, something(inherited, 0)) do event, index, turn
        @nospecialize event
        if (isnothing(inherited) || turn != id) && event isa Union{UserMessage,Followup,FinalResponse,ToolRequests}
            text = event isa ToolRequests ? getfield(event, :content) : eventtext(event)
            isempty(text) || push!(entries, NotebookEntry("message-$id-$index", turn, event isa Union{FinalResponse,ToolRequests}, text))
        end
    end
    entries
end

function branches(state, id)
    children = branches(latest(state, id))
    sort!([child for child in children if child.id === child.session && haskey(state.runs, child.session) && last(state.runs[child.session]).children === child.children]; by=child -> child.clock.scheduled)
end

branches(::Nothing) = ()
branches(run::RunHandle) = lock(entries -> Tuple(values(entries)), run.children)

struct Thread
    session::Session
    inherited::Int
    status::String
    children::Vector{Thread}
end

function threads(state, session, ancestors=())
    children = branches(state, session.id)
    inherited = Dict{Symbol,Int}(child.session => length(child.initial.history) for child in children)
    completed = Dict{Symbol,String}()
    for event in events(session)
        if event isa ActionResult{<:RunResult}
            child = event.value
            completed[child.session] = uppercasefirst(string(child.status))
        end
    end
    path = (ancestors..., session.id)
    ids = setdiff(union([child.session for child in children], keys(completed)), path)
    map(ids) do id
        child = threadhistory(state, id)
        prefix = get(inherited, id) do
            count(Returns(true), Iterators.takewhile(event -> event isa ActionResult{<:Contribution}, events(child)))
        end
        Thread(child, prefix, get(completed, id, ""), threads(state, child, path))
    end
end

function entries!(entries, thread::Thread)
    entries!(entries, thread.session, thread.inherited)
    foreach(child -> entries!(entries, child), thread.children)
    entries
end

function entries(state, chat)
    entries = entries!(NotebookEntry[], visible(chat))
    for message in messages(state, chat)
        entries!(entries, message)
        foreach(thread -> entries!(entries, thread), threads(state, message))
    end
    entries
end

turnid(id, number) = "$id:$number"

struct ThreadReply{T}
    id::Symbol
    input::T
end

function enqueue!(host, state, chat, agent, reply::ThreadReply)
    history = threadhistory(state, reply.id)
    source = latest(state, reply.id, history)
    number = count(event -> event isa UserMessage, events(history)) + 1
    runs = queue(state, reply.id)
    while any(run -> string(run.id) == turnid(reply.id, number), runs)
        number += 1
    end
    id = Symbol(turnid(reply.id, number))
    root = state.sessions[chat]
    configured = chatagent(agent, host, state, root)
    linked = reply.id in messageids(root)
    if linked
        updatehost!(host, state -> merge(state, (; owners=PersistentDict(state.owners, reply.id, chat))))
    end
    recipient = linked ? configured : worker(configured)
    handle = submit(recipient, source, reply.input; id,
        observe=notice -> observehost!(host, routed(notice, chat, reply.id)))
    ThreadReply(chat, handle)
end

function recipients!(targets, thread::Thread)
    id = thread.session.id
    targets[lowercase(string(id))] = id
    targets[agentid(id)] = id
    foreach(child -> recipients!(targets, child), thread.children)
    targets
end

function recipients(state, chat)
    targets = Dict{String,Symbol}()
    for (i, message) in enumerate(messages(state, state.sessions[chat]))
        targets[messageid(i)] = message.id
        foreach(thread -> recipients!(targets, thread), threads(state, message))
    end
    targets
end

function dispatchprompt(host, session, message::ChatMessage, adapt, client)
    state = hoststate(host)
    address = match(r"^@(\S+)(?:\s|$)", eventtext(message.input))
    if isnothing(address)
        submit(host, session, message; client, adapt)
    else
        name = lowercase(address[1])
        peers = meshpeers(computer(state.agent))
        peer = findfirst(pair -> lowercase(first(pair)) == name, peers)
        if isnothing(peer)
            recipient = if occursin(r"^m\d+$", name)
                only(id for (i, id) in enumerate(messageids(state.sessions[session])) if messageid(i) == name)
            else
                recipients(state, session)[name]
            end
            enqueue!(host, session, ThreadReply(recipient, message.input), adapt; client)
        else
            enqueue!(host, session, PeerMessage(first(peers[peer]), message), identity; client)
        end
    end
end
