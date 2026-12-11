import Base: Lockable, RefValue, Fix1, invokelatest, ScopedValues, @nospecializeinfer, @noinline, @kwdef
include("discovery.jl")
export Component, component, componentname, componenttools, implementation

export Event, Action, ActionResult, Failure, RunFailure, UserMessage, ToolCall, ToolRequests, ToolResult, ToolsCompleted, FinalResponse, Infer, ExecuteTools, StreamDelta, ContextChanged
export Session, appendhistory, nextactions, fork, compact, Commit, restore, Notice, ToolSpec, Invocation, SpawnIntent, ResultIntent, StatusIntent
export Plugin, AgentSpec, Run, RunHandle, spawnrun, swarm, stop!, PluginRegistry, pluginprofile, pluginvalues, updateplugins!, execute, perform
export Model, Authentication, authheaders, provider, requestbody, requesturl, responseevent, streamresponse, streamdeltas
export openaiprofile, openrouterprofile, codexprofile
export context, contexthistory, spawnplan, usage, limits, toolplan, toolcatalog, basetools, FileTools, ShellTools, CodeMode
export Journal, MemoryJournal, Skill, discoverskills, loadskills, mergesettings, loadsettings, baseplugins, defaultsettings, terminalactivityprofile
export Host, hoststate, activesession, install!, submit, command, commandcompletions, keybindings, keycommand, terminalview, plainview, jsonview, TerminalModel, launchterminal, launchcli, serveweb, terminalbuffer, renderterminal

export ComponentController, componentcatalog, setcomponent!, webstate, DraftAction, SessionLauncher, Screen, Assets, Asset, AttachedMessage
export subscribe, unsubscribe!

foreach(loadplugin, (
    "interaction.jl",
    "Dictation/dictation.jl",
    "protocol.jl",
    "plugin.jl",
    "settings.jl",
    "tools.jl",
    "assets.jl",
    "policy.jl",
    "registry.jl",
    "files.jl",
    "shell.jl",
    "code.jl",
    "runner.jl",
    "context.jl",
    "spawn.jl",
    "usage.jl",
    "limits.jl",
    "screen.jl",
    "journal.jl",
    "logging.jl",
    "skills.jl",
    "provider.jl",
    "pricing.jl",
    "authentication.jl",
    "models.jl",
    "commands.jl",
    "keybindings.jl",
    "presentation.jl",
    "ChatGPT/chatgpt.jl",
    "Codex/codex.jl",
    "LiveVoice/livevoice.jl",
    "responses.jl",
    "summaries.jl",
    "compaction.jl",
    "profile.jl",
    "host.jl",
    "chat.jl",
    "observers.jl",
    "themes.jl",
    "Web/web.jl",
    "Cloudflare/cloudflare.jl",
    "Terminal/terminal.jl",
    "Web/host.jl",
    "application.jl",
))

loadcomponents(@__DIR__)
const COMPONENTTYPES = componenttypes(@__MODULE__)
const BUILTINENTRIES = map(componententry, COMPONENTTYPES)
const DEFAULTENTRIES = filter(entry -> entry.isdefault, Tuple(BUILTINENTRIES))
