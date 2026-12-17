# A sibling's completed result is evidence, not a new child of the receiving run.
struct Contribution{T}
    result::RunResult{T}
end

replyvalue(value::Contribution) = replyvalue(value.result)
replydata(event::ActionResult{<:Contribution}) = replydata(ActionResult(event.id, event.value.result))
inherit(event::ActionResult{<:RunResult}) = ActionResult(event.id, Contribution(event.value))
inherit(event::ActionResult{<:Contribution}) = event
inherit(history, ::Nothing) = History(Event[inherit(event) for event in history if event isa ActionResult{<:Union{RunResult,Contribution}}])
inherit(history, through::Int) = History(collect(Event, Iterators.take(history, through)))

spawnplan(request) = spawnplan(Val(request.operation), request)

function spawnplan(::Val{:spawn}, request)
    arguments = request.arguments
    selection = history -> inherit(history, arguments.through)
    id = Symbol(arguments.name)
    SpawnIntent(fork(request.session, id; select=selection), UserMessage(arguments.prompt), id)
end

spawnplan(::Val{:result}, request) = ResultIntent(Symbol(request.arguments.name))
spawnplan(::Val{:status}, request) = StatusIntent()

struct Spawn <: Component end
implementation(::Spawn) = spawnplan

@kwdef struct SpawnAgent <: Arguments
    name::String
    prompt::String
    through::Union{Nothing,Int} = nothing
end

componenttools(::Type{Spawn}) = capabilities(
    Capability(:spawn, :spawn, "Start a named agent with prior agent results from this conversation, not the transcript. Set through to inherit exactly that many initial events instead (0 for isolation). Its reply arrives automatically.", SpawnAgent),
    Capability(:spawn, :agentresult, "Read a spawned agent result.", NamedTask; operation=:result),
    Capability(:spawn, :agents, "List child task states.", NoArguments; operation=:status),
)
componenttitle(::Type{Spawn}) = "Agents"
