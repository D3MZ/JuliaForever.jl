struct MessageRef <: Event
    id::Symbol
end

messageids(session::Session) = (event.id for event in session.history if event isa MessageRef)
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

contextstep!(history::Vector{Event}, ::MessageRef) = history
isreceipt(::MessageRef) = true

Base.@nospecializeinfer function latest(predicate, @nospecialize(history::Tuple))
    for index in length(history):-1:1
        event = history[index]
        predicate(event) && return event
    end
    nothing
end

reply(session::Session) = reply(latest(event -> event isa FinalResponse, session.history))
reply(::Nothing) = nothing
reply(event::FinalResponse) = eventtext(event)

lastreply(session::Session) = something(reply(session), "")
owner(state, id) = get(state.owners, id, id)
owner(host::Host, id) = request(value -> owner(value[], id), host.state)
routed(notice::Notice, chat) = Notice(notice.session, notice.run, notice.kind, notice.value, notice.at_ns, chat)
routed(notice::Notice, chat, message) = notice.session === message ? routed(notice, chat) : notice

messageid(index) = "m$index"

function messages(host, chat, request)
    state = hoststate(host)
    query = lowercase(strip(request.arguments.query))
    records = [message(state.sessions[id], index) for (index, id) in enumerate(messageids(state.sessions[chat])) if id !== request.session.id]
    filter(record -> record.id == query || occursin(query, lowercase(record.prompt)) || occursin(query, lowercase(something(record.reply, ""))), records)
end

message(session::Session, index) = (; id=messageid(index), prompt=eventtext(first(session.history)), reply=reply(session))

function chatagent(agent, host, state, chat)
    active = [messageid(index) for (index, id) in enumerate(messageids(chat)) if any(handle -> !istaskdone(handle.task), get(state.pending, id, ()))]
    instructions = "Handle this message independently. Use `messages` to look up other messages in this chat if needed. Chat: $(chat.id). Other messages running at submission ($(length(active))): [$(join(active, ", "))]."
    tool = ToolSpec(:messages, "Look up submitted prompts and finished replies in this chat by message ID or text. This never waits for a reply.", parameters((query=STRINGPROPERTY,)), arguments -> Invocation{:messages}(:search, arguments))
    plugins = merge(agent.plugins, (; messages=request -> messages(host, chat.id, request)))
    settings = merge(agent.settings, (; system=agent.settings.system * "\n\n" * instructions, tools=merge(agent.settings.tools, (; messages=tool))))
    AgentSpec(plugins, settings)
end

function enqueue!(host, state, session, agent, input::UserMessage)
    chat = state.sessions[session]
    id = Symbol(uuid4())
    prompt = Commit(id, Session(id), (input,))
    link = Commit(id, chat, (MessageRef(id),))
    journal = agent.plugins.journal
    journal(:append, prompt)
    journal(:append, link)
    initial = restore(prompt)
    updatehost(host, state -> merge(state, (; sessions=withentry(withentry(state.sessions, chat.id, restore(link)), id, initial), owners=withentry(state.owners, id, chat.id))))
    spawnrun(chatagent(agent, host, state, chat), initial; id, observe=notice -> observehost(host, routed(notice, chat.id, id)))
end

observechat(host, journal, notice, ::Val) = observehost(host, notice)

function observechat(host, journal, notice, ::Val{:finished})
    chat = notice.value
    ids = Set(messageids(chat))
    known = hoststate(host).sessions
    restored = [restore(journal(:load, id)) for id in messageids(chat) if !haskey(known, id)]
    request(host.state) do value
        state = value[]
        sessions, owners = state.sessions, state.owners
        for message in restored
            sessions = withentry(sessions, message.id, message)
            owners = withentry(owners, message.id, chat.id)
        end
        current = state.sessions[chat.id]
        chat = appendhistory(chat, Tuple(MessageRef(id) for id in messageids(current) if id ∉ ids))
        value[] = merge(state, (; sessions, owners))
        for message in restored
            publishhost(host, routed(Notice(message.id, message.id, :snapshot, message), chat.id))
        end
        observehost(host, Notice(chat.id, notice.run, :finished, chat, notice.at_ns))
    end
end
