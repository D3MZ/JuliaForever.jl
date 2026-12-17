# Another session's result is evidence, not a new branch of the receiving run.
struct Contribution{T}
    result::RunResult{T}
end

replyvalue(value::Contribution) = replyvalue(value.result)
replydata(event::ActionResult{<:Contribution}) = replydata(ActionResult(event.id, event.value.result))
completions(::Event) = ()
completions(event::ActionResult{<:RunResult}) = (event.value,)
completions(event::ActionResult{<:Contribution}) = (event.value.result,)
settle!(inbox::ActionInbox, event::ActionResult{<:Contribution}) = (delete!(inbox.pending, event.id); inbox)
inherit(event::ActionResult{<:RunResult}) = ActionResult(event.id, Contribution(event.value))
inherit(event::ActionResult{<:Contribution}) = event
inherit(history) = History(Event[inherit(event) for event in history if !isempty(completions(event))])

@kwdef struct SpawnAgent <: Arguments
    message_id::Union{Nothing,String} = nothing
    prompt::Union{Nothing,String} = nothing
    start::Union{Nothing,Int} = nothing
    stop::Union{Nothing,Int} = nothing
    watch::Union{Nothing,Bool} = nothing
end

@kwdef struct SendAgent <: Arguments
    agent::String
    message_id::Union{Nothing,String} = nothing
    prompt::Union{Nothing,String} = nothing
    start::Union{Nothing,Int} = nothing
    stop::Union{Nothing,Int} = nothing
    watch::Union{Nothing,Bool} = nothing
end

@kwdef struct AgentRef <: Arguments
    agent::String
end

@kwdef struct FindAgents <: Arguments
    agent::Union{Nothing,String} = nothing
end

struct Spawn <: Component end
implementation(::Spawn) = spawnplan
componenttitle(::Type{Spawn}) = "Agents"
componenttools(::Type{Spawn}) = capabilities(
    Capability(:spawn, :spawn, "Delegate independent reasoning to a new worker without delegation tools. Set message_id to current or an ID returned by messages to delegate a user request verbatim. For a specific task use prompt alone. Optional start and stop select a zero-based, half-open Unicode character range. A batch of only spawn/send hands answers directly to the user; watch=true requests one synthesis turn instead.", SpawnAgent),
    Capability(:spawn, :send, "Continue an idle worker in this notebook with its history and workspace. Use message_id for a verbatim request or prompt for a new task. Same range and watch options as spawn. If busy, use watch.", SendAgent),
    Capability(:spawn, :watch, "Subscribe to a worker's current or most recent run, even if already complete. Batch subscriptions for a single wake with all results. Do not poll.", AgentRef),
    Capability(:spawn, :agents, "List worker addresses and activity in this notebook. Supply agent for its latest result or current status. Never waits.", FindAgents),
    Capability(:spawn, :stop, "Cancel this worker and its descendants at the next action boundary.", AgentRef),
)

spawnplan(request) = spawnplan(Val(request.operation), request)
function spawnplan(::Val{:spawn}, request)
    session = fork(request.session, Symbol(uuid4()); select=inherit)
    SpawnIntent(session, taskinput(request), something(request.arguments.watch, false))
end
spawnplan(::Val{:send}, request) = SendIntent(request.arguments.agent, taskinput(request), something(request.arguments.watch, false))
spawnplan(::Val{:watch}, request) = WatchIntent(request.arguments.agent)
spawnplan(::Val{:stop}, request) = StopIntent(request.arguments.agent)
spawnplan(::Val{:agents}, request) = StatusIntent(request.arguments.agent)

function taskinput(request)
    (; message_id, prompt, start, stop) = request.arguments
    input = taskinput(request.session, message_id, prompt)
    passage(input, start, stop)
end

taskinput(session, ::Nothing, prompt::String) = UserMessage(prompt)
taskinput(session, ::Nothing, ::Nothing) = userinput(session)
taskinput(session, message::String, ::Nothing) = message == "current" ? userinput(session) : userinput(referenced(CONVERSATION[], message))
passage(input, ::Nothing, ::Nothing) = input
passage(input::UserMessage, start::Int, stop::Int) = UserMessage(passage(input.content, start, stop))
passage(input::AttachedMessage, start, stop) = AttachedMessage(passage(input.text, start, stop), input.files)
passage(text::AbstractString, start, stop) = String(SubString(text, nextind(text, 0, start + 1), nextind(text, 0, stop)))

function worker(agent)
    tools = filter(tool -> tool.owner !== :spawn, agent.settings.tools)
    system = agent.settings.system * "\n\n" * agent.settings.instructions.worker
    Agent(agent.plugins, merge(agent.settings, (; tools, system)); scheduler=agent.scheduler)
end

# The alias is for addressing only. Journals and workspaces always use the UUID.
agentid(id) = "a" * first(eachsplit(string(id), '-'))
workername(id) = "@" * agentid(id)
ticketdata(ticket) = (; ticket.agent, ticket.watch)
tooloutput(ticket::Assignment) = tooloutput(ticketdata(ticket))
ToolResult(run::Run, call, ticket::Assignment) = ToolResult(call.id, Output(write(run.agent.objects, ticketdata(ticket)), ticket))

function workers!(children, session, handle)
    for event in events(session)
        if event isa ActionResult{<:RunResult}
            children[event.value.session] = event.value
        end
    end
    for child in branches(handle)
        children[child.session] = child
    end
    children
end

function workers(run)
    children = Dict{Symbol,Union{RunHandle,RunResult}}()
    workers!(children, run, CONVERSATION[])
    children
end

workers!(children, run::Run, ::Nothing) = workers!(children, run.handle.checkpoint[], run.handle)
function workers!(children, run::Run, context)
    state = hoststate(context.host)
    for session in messages(state, state.sessions[context.chat])
        workers!(children, session, latest(state, session.id))
    end
    map!(child -> latest(state, child.session, child), values(children))
end

current(journal, handle::RunHandle) = handle
function current(journal, previous::RunResult)
    record = journal(:load, previous.session)
    record.run === previous.run ? previous : runresult(record.run, previous.session, true, step(restore(record).history))
end

function worker(run, name)
    address = messageaddress(name)
    child = only(child for (id, child) in workers(run) if address in (agentid(id), lowercase(string(id))))
    current(run.agent.journal, child)
end

function delegate!(run, source, input, reply, watch; id, account=nothing, onresult=reply)
    agent = worker(run.agent)
    function register(child)
        put!(reply.inbox, PendingReply(reply.id, watch))
        lock(run.handle.children) do entries
            entries[child.session] = child
        end
    end
    child = submit(agent, source, input; id, control=run.handle.control, observe=something(run.observe, identity), account, onresult, register, driver=childdriver(computer(agent), agent))
    Assignment(agentid(child.session), id, watch)
end

function realize(run, intent::SpawnIntent, reply)
    delegate!(run, intent.session, intent.input, reply, intent.watch; id=intent.session.id, account=Ref(branch(run.account)))
end

source(agent, handle::RunHandle) = handle
source(agent, result::RunResult) = Restoration(Session(result.session), agent.journal)
directory(run, ::Nothing) = run.handle.children
directory(run, context) = context.host.state

function realize(run, intent::SendIntent, reply)
    lock(directory(run, CONVERSATION[])) do _
        child = worker(run, intent.agent)
        if child isa RunHandle && !isready(child)
            (; status(child)..., submitted=false)
        else
            delegate!(run, source(run.agent, child), Followup(intent.input), reply, intent.watch; id=Symbol(uuid4()), onresult=reply ∘ Contribution)
        end
    end
end

result(handle::RunHandle) = fetch(handle.result)
result(value::RunResult) = value
runid(handle::RunHandle) = handle.id
runid(value::RunResult) = value.run
runstate(value::RunResult) = value.status

function realize(run, intent::WatchIntent, reply)
    child = worker(run, intent.agent)
    put!(reply.inbox, PendingReply(reply.id, true))
    submit(run.agent.scheduler, Job(reply ∘ Contribution ∘ result, child))
    Assignment(agentid(child.session), runid(child), true)
end

function realize(run, intent::StopIntent, reply)
    child = worker(run, intent.agent)
    child isa RunHandle && !isready(child) && stop!(child)
    status(child)
end

status(child::RunResult) = (; agent=agentid(child.session), status=runstate(child))
status(child::RunHandle) = (; agent=agentid(child.session), status=runstate(child), seconds=runseconds(child))
inspect(child::RunResult) = (; status(child)..., response=child.response, error=child.error)
inspect(child::RunHandle) = isready(child) ? inspect(result(child)) : status(child)
realize(run, intent::StatusIntent, reply) = inspect(run, intent.agent)
taskinput(journal, child::RunHandle) = child.input
taskinput(journal, child::RunResult) = userinput(Session(journal, child.session))

function inspect(run, ::Nothing)
    journal = run.agent.journal
    map(Tuple(values(workers(run)))) do child
        task = first(eventtext(taskinput(journal, child)), run.agent.settings.instructions.tool_label_chars)
        (; status(current(journal, child))..., task)
    end
end
inspect(run, name::String) = inspect(worker(run, name))
