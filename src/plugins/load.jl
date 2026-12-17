import Base: Lockable, RefValue, Fix1, invokelatest, ScopedValues, @nospecializeinfer, @noinline, @kwdef
include("discovery.jl")
export Component, component, componentname, componenttools, dependencies, implementation

export Event, Action, ActionResult, Failure, RunFailure, UserMessage, ToolCall, ToolRequests, ToolResult, ToolsCompleted, FinalResponse, Infer, ExecuteTools, StreamDelta
export Session, appendhistory, nextactions, fork, compact, Commit, restore, Notice, Capability, Arguments, Invocation, SpawnIntent, SendIntent, WatchIntent, StopIntent, StatusIntent
export Plugin, Agent, Run, RunHandle, submit, stop!, PluginRegistry, pluginprofile, pluginvalues, updateplugins!, execute, perform
export Context, Object, ObjectStore, Scheduler, Local, Remote, Job, Dependency
export Model, Authentication, authheaders, provider, requestbody, requesturl, responseevent, streamresponse, streamdeltas
export openaiprofile, openrouterprofile, codexprofile
export context, contexthistory, spawnplan, usage, limits, toolcatalog, basetools, FileTools, ShellTools, CodeMode
export Journal, MemoryJournal, Skill, discoverskills, loadskills, mergesettings, loadsettings, baseplugins, defaultsettings, terminalactivityprofile
export Host, hoststate, activesession, install!, submit, command, commandcompletions, keybindings, keycommand, terminalview, plainview, jsonview, TerminalModel, launchterminal, launchcli, serveweb, terminalbuffer, renderterminal

export ComponentController, componentcatalog, setcomponent!, webstate, DraftAction, SessionLauncher, Screen, Assets, Asset, AttachedMessage
export subscribe, unsubscribe!

foreach(loadplugin, (
    "interaction.jl",
    "Dictation/dictation.jl",
    "Object/object.jl",
    "protocol.jl",
    "Capability/capability.jl",
    "Scheduler/scheduler.jl",
    "plugin.jl",
    "settings.jl",
    "tools.jl",
    "assets.jl",
    "policy.jl",
    "registry.jl",
    "files.jl",
    "shell.jl",
    "Visual/visual.jl",
    "code.jl",
    "Agent/agent.jl",
    "usage.jl",
    "runner.jl",
    "context.jl",
    "spawn.jl",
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
    "Accounts/accounts.jl",
    "chat.jl",
    "observers.jl",
    "Questions/questions.jl",
    "LiveVoice/bridge.jl",
    "Controls/controls.jl",
    "Automations/automations.jl",
    "Keychain/keychain.jl",
    "Repair/repair.jl",
    "themes.jl",
    "Notebook/notebook.jl",
    "Web/web.jl",
    "Cloudflare/cloudflare.jl",
    "activity.jl",
    "transcript.jl",
    "Terminal/terminal.jl",
    "Web/host.jl",
    "application.jl",
    "Object/runtime.jl",
))

loadcomponents(@__DIR__)
const BUILTINENTRIES = declarations(@__MODULE__)
const DEFAULTENTRIES = filter(entry -> entry.isdefault, Tuple(BUILTINENTRIES))
