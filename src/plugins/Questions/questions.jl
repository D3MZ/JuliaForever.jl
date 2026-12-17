struct Conversation
    host::Host
    chat::Symbol
    client::String
end
const CONVERSATION = ScopedValues.ScopedValue{Union{Nothing,Conversation}}(nothing)

struct Decision
    id::UUID
    chat::Symbol
    kind::Symbol
    prompt::String
    choices::Vector{String}
    client::String
    ready::Base.Event
    answer::Base.RefValue{String}
end

struct ChatSettings
    policy::String
    project::String
end

struct Desk
    path::Union{Nothing,String}
    chats::Dict{String,ChatSettings}
    default::ChatSettings
    pending::Vector{Decision}
end

storage(journal::Journal, file) = joinpath(journal.directory, file)
storage(::MemoryJournal, file) = nothing
stored(path, type) = path !== nothing && isfile(path) ? JSON.parse(read(path, String), type) : type()
save!(path::AbstractString, data) = atomicwrite(io -> JSON.print(io, data), path)
save!(::Nothing, data) = nothing

const POLICIES = ("ask", "allow", "deny")
function Desk(journal, settings)
    path = storage(journal, "chats.json")
    chats = stored(path, Dict{String,ChatSettings})
    policy = settings.questions.policy
    Desk(path, chats, ChatSettings(policy, ""), Decision[])
end

chatsettings(desk, chat) = get(desk.chats, string(chat), desk.default)
function registerchat!(desk, chat, options=chatsettings(desk, chat))
    name = string(chat)
    save!(desk.path, merge(desk.chats, Dict(name => options)))
    desk.chats[name] = options
    options
end

restore(journal, chat::Session) = (restore(journal(:load, id)) for id in messageids(chat))

function restore(journal::Journal, chat::Session)
    ids = collect(Symbol, messageids(chat))
    turns = similar(ids, Session)
    Threads.@threads for i in eachindex(ids)
        turns[i] = Session(journal, ids[i])
    end
    turns
end

function restorechats(journal, desk, initial)
    sessions = PersistentDict{Symbol,Session}()
    owners = PersistentDict{Symbol,Symbol}()
    chats = (Session(journal, id) for id in Iterators.map(Symbol, keys(desk.chats)) if id !== initial.id)
    for chat in Iterators.flatten(((initial,), chats))
        sessions = PersistentDict(sessions, chat.id, chat)
        for turn in restore(journal, chat)
            sessions = PersistentDict(sessions, turn.id, turn)
            owners = PersistentDict(owners, turn.id, chat.id)
        end
    end
    sessions, owners
end

changed!(host, chat) = publishhost!(host, Notice(chat, :controls, :controls, nothing))
function dispatchcommand(host, selected, ::Val{:policy}, argument)
    lock(host.state) do value
        chat = target(value[], selected)
        desk = value[].desk
        current = chatsettings(desk, chat)
        policy = strip(argument)
        if isempty(policy)
            "Tool policy: $(current.policy) · /policy ask|allow|deny"
        else
            registerchat!(desk, chat, ChatSettings(policy, current.project))
            changed!(host, chat)
            "Tool policy: $policy"
        end
    end
end

struct Questions <: Component end
@kwdef struct Question <: Arguments
    prompt::String
    choices::Union{Nothing,Vector{String}} = nothing
end
componenttools(::Type{Questions}) = capabilities(
    Capability(:questions, :ask, "Suspend this run until the user answers a question. Omit choices for free text, or provide distinct options for single selection. Never request secrets.", Question),
    Capability(:questions, :approve, "Suspend for explicit user approval of a described action. A refusal means do not perform it.", Prompt),
)

function (service::Questions)(request)
    prompt = request.arguments.prompt
    if request.operation === :approve
        (; approved=permission(CONVERSATION[], request.run, prompt))
    else
        choices = something(request.arguments.choices, String[])
        answer = inquire(CONVERSATION[], request.run, :question, prompt, choices)
        isempty(answer) ? (; cancelled=true) : (; answer)
    end
end

shortid(item) = first(string(item.id), 8)
decisionview(item) = (; id=string(item.id), chat=string(item.chat), kind=string(item.kind), item.prompt, item.choices)
questions(desk) = filter(item -> item.kind !== :screen, desk.pending)

function inquire(context, run, kind, prompt, choices; client="")
    (; host, chat) = context
    inbox = run.handle.inbox
    item = Decision(uuid4(), chat, kind, prompt, choices, client, Base.Event(), Ref(""))
    lock(host.state) do state
        lock(waits -> push!(waits, item.ready), inbox.waits)
        push!(state[].desk.pending, item)
        changed!(host, chat)
    end
    timer = kind === :screen ? Timer(_ -> notify(item.ready), settings(host).questions.screen_timeout_seconds) : nothing
    try
        isactive(run) && wait(item.ready)
        item.answer[]
    finally
        timer === nothing || close(timer)
        lock(host.state) do state
            lock(waits -> delete!(waits, item.ready), inbox.waits)
            filter!(!isequal(item), state[].desk.pending)
            changed!(host, chat)
        end
    end
end

function deliver!(item::Decision, text)
    item.answer[] = text
    notify(item.ready)
end

function answer!(host, id, answer; client="")
    lock(host.state) do state
        item = only(item for item in state[].desk.pending if item.client == client && id in (shortid(item), string(item.id)))
        deliver!(item, isempty(item.choices) ? String(answer) : item.choices[parse(Int, answer)])
        "Answered."
    end
end

dispatchcommand(host, selected, ::Val{:answer}, argument) = answer!(host, split(argument; limit=2)...)

function describe(item::Decision)
    choices = join(("$index · $choice" for (index, choice) in enumerate(item.choices)), "    ")
    hint = isempty(choices) ? "TEXT" : "NUMBER"
    join(filter(!isempty, ("$(item.chat) · $(titlecase(string(item.kind)))", item.prompt, choices, "/answer $(shortid(item)) $hint")), '\n')
end

function dispatchcommand(host, selected, ::Val{:questions}, _)
    items = lock(state -> questions(state[].desk), host.state)
    isempty(items) ? "No pending requests." : join(describe.(items), "\n\n")
end

permission(context, run, prompt) = inquire(context, run, :approval, prompt, ["Allow once", "Deny"]) == "Allow once" && isactive(run)
authorize(::Nothing, run, call) = isactive(run) ? nothing : (; approved=false)
toolpolicy(context::Conversation, settings) = lock(state -> chatsettings(state[].desk, context.chat).policy, context.host.state)
toolpolicy(::Nothing, settings) = settings.questions.policy
function authorize(context, run, call)
    policy = toolpolicy(context, run.agent.settings)
    if !isactive(run)
        (; approved=false, reason="Run stopped.")
    elseif call.name in (:ask, :approve) || policy == "allow"
        nothing
    elseif policy == "deny"
        (; approved=false, reason="Tools denied by conversation policy.")
    elseif call.name === :connection || permission(context, run, "$(call.name)\n$(JSON.json(call.arguments))")
        nothing
    else
        (; approved=false, reason="User denied this tool call.")
    end
end
