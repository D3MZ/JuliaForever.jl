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
    inbox::ActionInbox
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
    settings.questions.screen_timeout_seconds > 0 || throw(ArgumentError("Set a positive screen timeout."))
    settings.keychain.timeout_seconds > 0 || throw(ArgumentError("Set a positive Keychain request timeout."))
    path = storage(journal, "chats.json")
    chats = stored(path, Dict{String,ChatSettings})
    policy = settings.questions.policy
    policy in POLICIES && all(chat -> chat.policy in POLICIES, values(chats)) || throw(ArgumentError("Choose a tool policy: $(join(POLICIES, ", "))."))
    Desk(path, chats, ChatSettings(policy, ""), Decision[])
end

chatsettings(desk, chat) = get(desk.chats, string(chat), desk.default)
function registerchat!(desk, chat, options=chatsettings(desk, chat))
    name = string(chat)
    save!(desk.path, merge(desk.chats, Dict(name => options)))
    desk.chats[name] = options
    options
end

function restorechats(journal, desk, initial)
    sessions = PersistentDict{Symbol,Session}()
    owners = PersistentDict{Symbol,Symbol}()
    chats = (Session(journal, id) for id in Iterators.map(Symbol, keys(desk.chats)) if id !== initial.id)
    for chat in Iterators.flatten(((initial,), chats))
        sessions = PersistentDict(sessions, chat.id, chat)
        for id in messageids(chat)
            sessions = PersistentDict(sessions, id, restore(journal(:load, id)))
            owners = PersistentDict(owners, id, chat.id)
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
        elseif policy in POLICIES
            registerchat!(desk, chat, ChatSettings(policy, current.project))
            changed!(host, chat)
            "Tool policy: $policy"
        else
            InvalidCommand(commandsyntax(:policy))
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
    if isempty(strip(prompt))
        (; error="Enter a question.")
    elseif request.operation === :approve
        (; approved=permission(CONVERSATION[], request.run, prompt))
    else
        choices = something(request.arguments.choices, String[])
        if !allunique(choices) || any(isempty ∘ strip, choices)
            (; error="Supply distinct nonempty choices.")
        else
            answer = inquire(CONVERSATION[], request.run, :question, prompt, choices)
            isempty(answer) ? (; cancelled=true) : (; answer)
        end
    end
end

shortid(item) = first(string(item.id), 8)
decisionview(item) = (; id=string(item.id), chat=string(item.chat), kind=string(item.kind), item.prompt, item.choices)
questions(desk) = filter(item -> item.kind !== :screen, desk.pending)

function inquire(context, run, kind, prompt, choices; client="")
    (; host, chat) = context
    inbox = run.handle.inbox
    item = Decision(uuid4(), chat, kind, prompt, choices, client, inbox)
    channel = Channel{String}(1)
    lock(host.state) do state
        lock(inbox.waits) do waits
            waits[item.id] = channel
            isactive(run) || put!(channel, "")
        end
        push!(state[].desk.pending, item)
        changed!(host, chat)
    end
    timer = kind === :screen ? Timer(_ -> deliver!(item, ""), settings(host).questions.screen_timeout_seconds) : nothing
    try
        take!(channel)
    finally
        timer === nothing || close(timer)
        lock(host.state) do state
            lock(waits -> delete!(waits, item.id), inbox.waits)
            filter!(!isequal(item), state[].desk.pending)
            changed!(host, chat)
        end
    end
end

function deliver!(item, answer)
    lock(item.inbox.waits) do waits
        channel = pop!(waits, item.id, nothing)
        if channel === nothing || isready(channel)
            InvalidCommand("This request is no longer pending.")
        else
            put!(channel, answer)
            "Answered."
        end
    end
end

function answer!(host, id, answer; client="")
    lock(host.state) do state
        matches = filter(item -> item.client == client && id in (shortid(item), string(item.id)), state[].desk.pending)
        length(matches) == 1 ? answer!(only(matches), answer) : InvalidCommand("Choose a pending request.")
    end
end

function answer!(item::Decision, answer)
    index = tryparse(Int, answer)
    if isempty(strip(answer))
        InvalidCommand("Enter an answer.")
    elseif isempty(item.choices)
        deliver!(item, String(answer))
    elseif index !== nothing && checkbounds(Bool, item.choices, index)
        deliver!(item, item.choices[index])
    else
        InvalidCommand("Choose an option by number.")
    end
end

function dispatchcommand(host, selected, ::Val{:answer}, argument)
    parts = split(argument; limit=2)
    length(parts) == 2 ? answer!(host, parts...) : InvalidCommand(commandsyntax(:answer))
end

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
authorize(::Nothing, run, call) = nothing
function authorize(context, run, call)
    policy = lock(state -> chatsettings(state[].desk, context.chat).policy, context.host.state)
    if !isactive(run)
        (; error="Run stopped.")
    elseif call.name in (:ask, :approve) || policy == "allow"
        nothing
    elseif policy == "deny"
        (; error="Tools denied by conversation policy.")
    elseif call.name === :connection || permission(context, run, "$(call.name)\n$(JSON.json(call.arguments))")
        nothing
    else
        (; error="User denied this tool call. Do not retry it.")
    end
end
