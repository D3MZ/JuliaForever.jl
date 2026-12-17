struct Controls
    root::String
end
component(::Type{Controls}, options) = Controls(abspath(options.root))
componenttitle(::Type{Controls}) = "Application controls"

@kwdef struct Operation <: Arguments
    action::String
    value::Union{Nothing,String} = nothing
end

const PREFERENCES = (:model, :thinking, :fastmodel, :fastthinking, :themes, :skills)
const NAVIGATION = (:new, :switch, :project)
componenttools(::Type{Controls}) = capabilities(
    Capability(:controls, :application, "Discover application operations with action=help. Read screen, inspect/edit web notebook, list conversations, locate private repair traces with action=repairs, change settings, switch or create chats and projects. Supply value for commands.", Operation),
)

function (control::Controls)(request)
    context = CONVERSATION[]
    (; action, value) = request.arguments
    operate(control, context, request, Val(Symbol(action)), something(value, ""))
end

hasnotebook(context) = startswith(context.client, "web:")

function operate(control, context, request, ::Val{:help}, value)
    tools = request.run.agent.capabilities
    commands = Tuple(commandsyntax(name) for name in (NAVIGATION..., PREFERENCES...))
    schedules = haskey(tools, :schedule) ? ("schedules",) : ()
    repairs = isnothing(context.host.repair) ? () : ("repairs",)
    notebooks = hasnotebook(context) ? ("notebook",) : ()
    (; actions=("help", "screen", notebooks..., "conversations", "settings", repairs..., schedules..., commands...), notebook="Web tab only. Empty value reads numbered rows (including saved drafts; ask before reading). JSON value {snapshot,start,count,rows} replaces count rows from 1-based start with Markdown strings; count 0 inserts, [] removes. {undo:token} reverses the last edit. Re-read after edits or timeout. Journal unchanged.", usage="Use the command name without / as action and its argument as value.", tools=keys(tools))
end

function operate(control, context, request, ::Val{:repairs}, value)
    rows = Iterators.map(repairstatus, Iterators.reverse(incidents(context.host.repair)))
    Tuple((; row.title, row.stage, row.detail, row.request..., row.log) for row in rows if haskey(row, :log))
end

function operate(control, context, request, ::Val{:settings}, value)
    settings = context.host.state.value[].agent.settings
    (; model=settings.model.model, thinking=settings.model.thinking, fast=fastsettings(settings), theme=settings.theme, skills=settings.skills.selected)
end

function operate(control, context, request, ::Val{:conversations}, value)
    lock(context.host.state) do state
        (; sessions, desk) = state[]
        (; current=context.chat, conversations=Tuple((; id, chatsettings(desk, id).project, turns=count(_ -> true, messageids(sessions[id]))) for id in keys(sessions) if owner(state[], id) == id))
    end
end

function operate(control, context, request, ::Val{:screen}, value)
    inquire(context, request.run, :screen, "", String[]; client=context.client)
end

function operate(control, context, request, action::Val{name}, value) where name
    (; host, chat, client) = context
    if name in NAVIGATION
        session = dispatchcommand(host, chat, action, value)
        if session isa Session
            publishhost!(host, Notice(session.id, :controls, :navigate, client))
            (; conversation=session.id, navigation=!isempty(client))
        else
            session
        end
    elseif name in PREFERENCES || name === :schedules
        result = dispatchcommand(host, chat, action, value)
        changed!(host, chat)
        string(result)
    end
end

function dispatchcommand(host, selected, ::Val{:project}, argument)
    name = String(match(r"^[\p{L}\p{N}_-][\p{L}\p{N}_. -]*\z", strip(argument)).match)
    lock(host.state) do value
        state = value[]
        control = state.agent.plugins.controls
        id = Symbol(name)
        if haskey(state.sessions, id)
            switchsession!(value, selected, state.sessions[id])
        else
            mkdir(joinpath(control.root, name))
            options = ChatSettings(chatsettings(state.desk, target(state, selected)).policy, name)
            addsession!(value, selected, Session(id), options)
        end
    end
end

project(plugin::Union{FileTools,ShellTools}, metadata::NamedTuple{(:root,)}) = typeof(plugin)(metadata.root)

function projectagent(host, state, chat)
    (; agent, desk) = state
    name = chatsettings(desk, chat).project
    if isempty(name)
        agent
    else
        root = realpath(joinpath(agent.plugins.controls.root, name))
        context = Cordis.Context(host.registry.runtime)
        scoped = foldl((scope, role) -> Cordis.intercept(scope, role, (; root)), (:files, :shell); init=context)
        plugins = merge(agent.plugins, bindings(scoped, (:files, :shell)))
        Agent(plugins, agent.settings; scheduler=agent.scheduler)
    end
end

function operate(control, context, request, ::Val{:notebook}, value)
    if hasnotebook(context)
        command = isempty(value) ? "{}" : JSON.json(JSON.parse(value))
        result = inquire(context, request.run, :screen, command, String[]; client=context.client)
        isempty(result) ? (; confirmed=false) : result
    else
        (; available=false)
    end
end
