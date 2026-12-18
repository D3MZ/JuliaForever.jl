struct Conversation
    host::Host
    chat::Symbol
    client::String
end
const CONVERSATION = ScopedValues.ScopedValue{Union{Nothing,Conversation}}(nothing)

struct ChatSettings
    project::String
end

struct Desk
    path::Union{Nothing,String}
    chats::Dict{String,ChatSettings}
end

function Desk(journal)
    path = storage(journal, "chats.json")
    Desk(path, stored(path, Dict{String,ChatSettings}))
end

chatsettings(desk, chat) = get(desk.chats, string(chat), ChatSettings(""))
function registerchat!(desk, chat, options)
    name = string(chat)
    save!(desk.path, merge(desk.chats, Dict(name => options)))
    desk.chats[name] = options
    options
end

references(value) = visualassets(value)
references(asset::Asset) = (asset,)
references(event::Union{UserMessage,Followup}) = attachments(event)
references(event::ToolsCompleted) = Iterators.flatmap(references, event.results)
references(event::ActionResult{<:ToolExecution}) = references(event.value.result)
references(result::ToolResult) = references(result.value.preview)
references(session::Session) = Iterators.flatmap(references, events(session))

# Only collect files owned by the removed chat. Forks can share the same asset IDs.
function Base.delete!(journal::Journal, assets::Assets, chat::Session)
    removed = Set(slots(chat))
    files = Dict(asset.id => asset for id in removed for asset in references(Session(journal, id)))
    for id in setdiff(journal(:list, nothing), removed)
        for asset in references(Session(journal, id))
            delete!(files, asset.id)
        end
    end
    desk = Desk(journal)
    save!(desk.path, delete!(desk.chats, string(chat.id)))
    rm(notebookpath(journal, string(chat.id)); force=true)
    for id in removed
        rm(journalpath(journal, id))
        lock(tails -> delete!(tails, id), journal.tails)
    end
    foreach(asset -> rm(pathofasset(assets, asset)), values(files))
    journal
end

struct Sessions{J}
    journal::J
    index::PersistentDict{Symbol,Union{Symbol,Session}}
end

function Sessions(journal, desk, initial)
    index = PersistentDict{Symbol,Union{Symbol,Session}}()
    for name in keys(desk.chats)
        id = Symbol(name)
        index = PersistentDict(index, id, id)
    end
    Sessions(journal, PersistentDict(index, initial.id, initial))
end

Sessions(sessions::Sessions, session::Session) = Sessions(sessions.journal, PersistentDict(sessions.index, session.id, session))
Base.keys(sessions::Sessions) = keys(sessions.index)
Base.haskey(sessions::Sessions, id) = haskey(sessions.index, id)
Base.getindex(sessions::Sessions, id) = resolve(sessions, sessions.index[id])
Base.get(sessions::Sessions, id, default) = haskey(sessions, id) ? sessions[id] : default
resolve(sessions::Sessions, session::Session) = session
resolve(sessions::Sessions, id::Symbol) = Session(sessions.journal, id)

threadhistory(state, id) = haskey(state.sessions, id) ? state.sessions[id] : Session(state.agent.journal, id)

struct MessageRef <: Event
    id::Symbol
end

chatids(state) = sort!([id for id in keys(state.sessions) if owner(state, id) === id]; by=string)
conversations(state) = (state.sessions[id] for id in chatids(state))

runlabel(status, active) = active > 1 ? "$active running" : (active == 1 ? "Running" : status)
messageids(session) = (event.id for event in events(session) if event isa MessageRef)
messages(state, session::Session) = (threadhistory(state, id) for id in messageids(session))
events(state, session::Session) = Iterators.flatmap(event -> events(state, event), events(session))
events(state, event::Event) = (event,)
events(state, ref::MessageRef) = events(threadhistory(state, ref.id))
slots(session::Session) = Iterators.flatten(((session.id,), messageids(session)))
slots(view::NamedTuple) = Iterators.flatten(((view.session,), view.turns))
ischatentry(event) = event isa Union{MessageRef,ScreenEvent}
visible(session::Session) = any(ischatentry, session.history) ? Session(session.id, History(filter(!ischatentry, session.history))) : session

iscontext(::MessageRef) = false
isreceipt(::MessageRef) = true

function latest(predicate, history::Union{Tuple,AbstractVector})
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

userinput(event::UserMessage) = event
userinput(event::PromptRevision) = event.value
userinput(event::Followup) = event.input
userinput(session::Session) = userinput(latest(event -> event isa Union{UserMessage,PromptRevision,Followup}, session.history))
eventtext(event::Followup) = eventtext(event.input)
attachments(event::Followup) = attachments(event.input)
messageaddress(name) = chopprefix(lowercase(strip(name)), "@")

function referenced(context, name)
    state = hoststate(context.host)
    address = messageaddress(name)
    id = only(id for (index, id) in enumerate(messageids(state.sessions[context.chat])) if messageid(index) == address)
    threadhistory(state, id)
end

function messages(host, chat, request)
    state = hoststate(host)
    query = messageaddress(request.arguments.query)
    exact = occursin(r"^m\d+$", query)
    records = (message(threadhistory(state, id), index) for (index, id) in enumerate(messageids(state.sessions[chat])) if !exact || messageid(index) == query)
    matches(record) = exact || occursin(query, lowercase(record.prompt)) || occursin(query, lowercase(something(record.reply, "")))
    Tuple(Iterators.filter(matches, records))
end

function message(session, index)
    response = latest(event -> event isa Union{UserMessage,PromptRevision,Followup,FinalResponse}, session.history)
    (; id=messageid(index), prompt=eventtext(userinput(session)), reply=response isa FinalResponse ? eventtext(response) : nothing)
end

@kwdef struct FindMessages <: Arguments
    query::String
end

function chatagent(agent, host, state, chat)
    active = [messageid(index) for (index, id) in enumerate(messageids(chat)) if !isempty(pending(state, id))]
    instructions = "Handle this message independently. Use `messages` to look up other messages in this chat if needed. Chat: $(chat.id). Other messages running at submission ($(length(active))): [$(join(active, ", "))]."
    tool = Capability(:messages, :messages, "Look up notebook evidence by exact message ID, text or empty query for all. Returns the latest user prompt and finished reply for each message, including the current one. Never waits.", FindMessages; operation=:search)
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

archive!(state, journal, chat) = state

# A completed turn can be reopened by its journal ID. Wait for its entire live
# family: a coordinator can return before the subscriptions it owns finish.
isfinished(run::RunHandle) = isready(run) && all(isfinished, branches(run))

function archive!(state, journal::Journal, chat)
    index, runs, owners = state.sessions.index, state.runs, state.owners
    resident = Set((state.active, chat))
    for (id, handles) in state.runs
        if all(isfinished, handles)
            runs = Base.delete(runs, id)
        else
            push!(resident, id, owner(state, id))
        end
    end
    # Copied and restored turns have journal records but no run queue.
    for (id, source) in index
        if source isa Session && id ∉ resident
            if haskey(owners, id)
                index = Base.delete(index, id)
                owners = Base.delete(owners, id)
                lock(tails -> delete!(tails, id), journal.tails)
            elseif haskey(state.runs, id) || haskey(state.desk.chats, string(id))
                index = PersistentDict(index, id, id)
                lock(tails -> delete!(tails, id), journal.tails)
            end
        end
    end
    merge(state, (; sessions=Sessions(journal, index), runs, owners))
end

function recordmessage!(host, chat, agent, message, events)
    id = message.id
    prompt = Commit(id, Session(id), events)
    link = Commit(id, chat, (MessageRef(id),))
    journal = agent.journal
    journal(:append, prompt)
    journal(:append, link)
    initial = restore(prompt)
    updatehost!(host, state -> remember(archive!(state, journal, chat.id), restore(link), (initial,)))
    initial
end

function remember(state, chat::Session, turns)
    sessions = Sessions(state.sessions, chat)
    owners = state.owners
    for turn in turns
        sessions = Sessions(sessions, turn)
        owners = PersistentDict(owners, turn.id, chat.id)
    end
    merge(state, (; sessions, owners))
end

function snapshots!(host, chat, turns)
    for turn in turns
        publishhost!(host, routed(Notice(turn.id, turn.id, :snapshot, turn), chat.id))
    end
end

fork(event::Event, ids) = event
fork(ref::MessageRef, ids) = MessageRef(ids[ref.id])

function fork!(turns, state, source::Session)
    ids = Dict(id => Symbol(uuid4()) for id in messageids(source))
    append!(turns, (fork(threadhistory(state, id), ids[id]) for id in messageids(source)))
    chat = Session(source.id, History(collect(Event, fork(event, ids) for event in events(source))))
    for slot in Iterators.flatten((turns, (chat,)))
        state.agent.journal(:append, Commit(slot.id, Session(slot.id), Tuple(slot.history)))
    end
    archive!(remember(state, chat, turns), state.agent.journal, chat.id)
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
        value[] = archive!(remember(state, chat, restored), journal, chat.id)
        snapshots!(host, chat, restored)
        observehost!(host, Notice(chat.id, notice.run, :finished, chat, notice.at_ns))
    end
end
