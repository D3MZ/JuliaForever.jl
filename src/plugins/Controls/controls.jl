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
componenttools(::Type{Controls}) = (
    application=Capability(:controls, :application, "Discover application operations with action=help. Read screen, list conversations, change settings, switch or create chats and projects. Supply value for commands. Use schedule for automations.", Operation),
)

function (control::Controls)(request)
    context = CONVERSATION[]
    (; action, value) = request.arguments
    operate(control, context, request, Val(Symbol(action)), something(value, ""))
end

function operate(control, context, request, ::Val{:help}, value)
    tools = request.run.agent.capabilities
    commands = Tuple(commandsyntax(name) for name in (NAVIGATION..., PREFERENCES...))
    (; actions=("help", "screen", "conversations", "settings", "schedules", commands...), usage="Use the command name without / as action and its argument as value.", tools=keys(tools))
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
    if isempty(context.client)
        (; error="This run has no attached display.")
    else
        screen = inquire(context, request.run, :screen, "", String[]; client=context.client)
        isempty(screen) ? (; error="Display did not respond.") : screen
    end
end

function operate(control, context, request, action::Val{name}, value) where name
    (; host, chat, client) = context
    if name in NAVIGATION
        session = dispatchcommand(host, chat, action, value)
        if session isa InvalidCommand
            (; error=session.message)
        else
            publishhost(host, Notice(session.id, :controls, :navigate, client))
            (; conversation=session.id, navigation=!isempty(client))
        end
    elseif name in PREFERENCES || name === :schedules
        result = dispatchcommand(host, chat, action, value)
        changed!(host, chat)
        string(result)
    else
        (; error="Unknown operation. Use help.")
    end
end

function dispatchcommand(host, selected, ::Val{:project}, argument)
    name = String(strip(argument))
    lock(host.state) do value
        state = currenthost(host, value[])
        control = get(state.agent.plugins, :controls, nothing)
        if !(control isa Controls)
            InvalidCommand("Application controls are disabled.")
        elseif !occursin(r"^[\p{L}\p{N}_-][\p{L}\p{N}_. -]*$", name) || ispath(joinpath(control.root, name)) || haskey(state.sessions, Symbol(name))
            InvalidCommand("Choose a new project name, not a path or existing chat.")
        else
            mkdir(joinpath(control.root, name))
            options = ChatSettings(chatsettings(state.desk, target(state, selected)).policy, name)
            addsession!(value, selected, Session(Symbol(name)), options)
        end
    end
end

function projectagent(state, chat)
    (; agent, desk) = state
    name = chatsettings(desk, chat).project
    if isempty(name)
        agent
    else
        control = get(agent.plugins, :controls, nothing)
        control isa Controls || throw(ArgumentError("Enable application controls to open project $name."))
        root = joinpath(control.root, name)
        isdir(root) || throw(ArgumentError("Missing project: $name"))
        plugins = merge(agent.plugins, (; (key => type(root) for (key, type) in (:shell => ShellTools, :files => FileTools) if get(agent.plugins, key, nothing) isa type)...))
        Agent(plugins, agent.settings; scheduler=agent.scheduler)
    end
end
