struct MessageRef <: Event
    id::Symbol
end

conversations(state) = sort!([session for session in values(state.sessions) if owner(state, session.id) === session.id]; by=session -> string(session.id))

runlabel(status, active) = active > 1 ? "$active running" : (active == 1 ? "Running" : status)
messageids(session) = (event.id for event in events(session) if event isa MessageRef)
messages(state, session::Session) = (state.sessions[id] for id in messageids(session))
events(state, session::Session) = Iterators.flatmap(event -> events(state, event), events(session))
events(state, event::Event) = (event,)
events(state, ref::MessageRef) = events(state.sessions[ref.id])
slots(session::Session) = Iterators.flatten(((session.id,), messageids(session)))
slots(view::NamedTuple) = Iterators.flatten(((view.session,), view.turns))
visible(session::Session) = visible(session, latest(event -> event isa MessageRef, session.history))
visible(session::Session, ::Nothing) = session
visible(session::Session, ::MessageRef) = Session(session.id, visible(session.history))

Base.@nospecializeinfer function visible(@nospecialize(history::Tuple))
    events = Event[]
    sizehint!(events, length(history))
    for index in 1:length(history)
        event = history[index]
        event isa MessageRef || push!(events, event)
    end
    Tuple(events)
end

iscontext(::MessageRef) = false
isreceipt(::MessageRef) = true

@nospecializeinfer function latest(predicate, @nospecialize(history::Tuple))
    index = findlast(predicate, history)
    isnothing(index) ? nothing : history[index]
end

reply(session::Session) = reply(latest(event -> event isa FinalResponse, session.history))
reply(::Nothing) = nothing
reply(event::FinalResponse) = eventtext(event)

lastreply(session) = something(reply(session), "")
owner(state, id) = get(state.owners, id, id)
owner(host::Host, id) = lock(value -> owner(value[], id), host.state)
routed(notice::Notice, chat) = Notice(notice.session, notice.run, notice.kind, notice.value, notice.at_ns, chat)
routed(notice::Notice, chat, message) = notice.session === message ? routed(notice, chat) : notice

messageid(index) = "m$index"

function messages(host, chat, request)
    state = hoststate(host)
    query = lowercase(strip(request.arguments.query))
    records = [message(state.sessions[id], index) for (index, id) in enumerate(messageids(state.sessions[chat])) if id !== request.session.id]
    matches(record) = record.id == query || occursin(query, lowercase(record.prompt)) || occursin(query, lowercase(something(record.reply, "")))
    Tuple(Iterators.filter(matches, records))
end

message(session, index) = (; id=messageid(index), prompt=eventtext(first(session.history)), reply=reply(session))

@kwdef struct FindMessages <: Arguments
    query::String
end

function chatagent(agent, host, state, chat)
    active = [messageid(index) for (index, id) in enumerate(messageids(chat)) if !isempty(pending(state, id))]
    instructions = "Handle this message independently. Use `messages` to look up other messages in this chat if needed. Chat: $(chat.id). Other messages running at submission ($(length(active))): [$(join(active, ", "))]."
    tool = Capability(:messages, :messages, "Look up prior spoken or typed prompts and finished replies in this chat by message ID or text. Use an empty query for all messages. This never waits for a reply.", FindMessages; operation=:search)
    plugins = merge(agent.plugins, (; messages=request -> messages(host, chat.id, request)))
    tools = merge(agent.settings.tools, (; messages=tool))
    settings = merge(agent.settings, (; system=agent.settings.system * "\n\n" * instructions, tools))
    Agent(plugins, settings; scheduler=agent.scheduler)
end

struct ChatMessage{T}
    id::Symbol
    input::UserMessage{T}
end

ChatMessage(input::UserMessage) = ChatMessage(Symbol(uuid4()), input)
Session(message::ChatMessage) = Session(message.id, (message.input,))

submit(host::Host, selected, input::UserMessage; options...) = submit(host, selected, ChatMessage(input); options...)
submit(host::Host, selected, message::ChatMessage; adapt=identity, client="") = enqueue!(host, selected, message, adapt; client)

function enqueue!(host, state, session, agent, message::ChatMessage)
    chat = state.sessions[session]
    id = message.id
    initial = recordmessage!(host, chat, agent, message, (message.input,))
    submit(chatagent(agent, host, state, chat), initial; id, observe=notice -> observehost!(host, routed(notice, chat.id, id)))
end

function recordmessage!(host, chat, agent, message, events)
    id = message.id
    prompt = Commit(id, Session(id), events)
    link = Commit(id, chat, (MessageRef(id),))
    journal = agent.journal
    journal(:append, prompt)
    journal(:append, link)
    initial = restore(prompt)
    updatehost!(host, state -> remember(state, restore(link), (initial,)))
    initial
end

function remember(state, chat::Session, turns)
    sessions = PersistentDict(state.sessions, chat.id, chat)
    owners = state.owners
    for turn in turns
        sessions = PersistentDict(sessions, turn.id, turn)
        owners = PersistentDict(owners, turn.id, chat.id)
    end
    merge(state, (; sessions, owners))
end

function snapshots!(host, chat, turns)
    for turn in turns
        publishhost!(host, routed(Notice(turn.id, turn.id, :snapshot, turn), chat.id))
    end
end

fork!(turns, state, event::Event) = event
function fork!(turns, state, ref::MessageRef)
    turn = fork(state.sessions[ref.id], Symbol(uuid4()))
    push!(turns, turn)
    MessageRef(turn.id)
end

function fork!(turns, state, source::Session)
    chat = Session(source.id, Tuple(fork!(turns, state, event) for event in events(source)))
    for slot in Iterators.flatten((turns, (chat,)))
        state.agent.journal(:append, Commit(slot.id, Session(slot.id), slot.history))
    end
    remember(state, chat, turns)
end

observechat(host, journal, notice, ::Val) = observehost!(host, notice)

function observechat(host, journal, notice, ::Val{:finished})
    chat = notice.value
    ids = Set(messageids(chat))
    known = hoststate(host).sessions
    restored = [restore(journal(:load, id)) for id in messageids(chat) if !haskey(known, id)]
    lock(host.state) do value
        state = value[]
        current = state.sessions[chat.id]
        chat = appendhistory(chat, Tuple(MessageRef(id) for id in messageids(current) if id ∉ ids))
        value[] = remember(state, chat, restored)
        snapshots!(host, chat, restored)
        observehost!(host, Notice(chat.id, notice.run, :finished, chat, notice.at_ns))
    end
end
