export Event, Action, ActionResult, Failure, RunFailure, UserMessage, ToolCall, ToolRequests, ToolResult, ToolsCompleted, FinalResponse, Infer, ExecuteTools, StreamDelta, ContextChanged
export Session, appendhistory, nextactions, fork, compact, Commit, restore, Notice, ToolSpec, Invocation, SpawnIntent, ResultIntent, StatusIntent
export Plugin, AgentSpec, Run, RunHandle, spawnrun, swarm, stop!, PluginRegistry, pluginprofile, pluginvalues, updateplugins!, execute, perform
export Model, Authentication, authheaders, provider, requestbody, requesturl, responseevent, streamresponse, streamdeltas
export openaiprofile, openrouterprofile, codexprofile
export context, contexthistory, spawnplan, usage, limits, toolplan, toolcatalog, basetools, FileTools, ShellTools, CodeMode
export Journal, MemoryJournal, Skill, discoverskills, loadskills, configuration, readconfig, baseplugins, defaultsettings, configuredagent, terminalactivityprofile
export Host, hoststate, activesession, install!, submit, command, commandcompletions, keybindings, keycommand, terminalview, plainview, jsonview, TerminalModel, launchterminal, launchcli, serveweb, terminalbuffer, renderterminal

export ComponentController, componentcatalog, setcomponent!, webstate, DraftAction, SessionLauncher, Screen, Assets, Asset, AttachedMessage
export subscribe, unsubscribe!

include("interaction.jl")
include("Dictation/dictation.jl")
include("protocol.jl")
include("plugin.jl")
include("tools.jl")
include("assets.jl")
include("policy.jl")
include("mailbox.jl")
include("registry.jl")
include("files.jl")
include("shell.jl")
include("code.jl")
include("runner.jl")
include("context.jl")
include("spawn.jl")
include("usage.jl")
include("limits.jl")
include("screen.jl")
include("journal.jl")
include("logging.jl")
include("skills.jl")
include("configuration.jl")
include("provider.jl")
include("authentication.jl")
include("models.jl")
include("commands.jl")
include("keybindings.jl")
include("presentation.jl")
include("ChatGPT/chatgpt.jl")
include("Codex/codex.jl")
include("LiveVoice/livevoice.jl")
include("responses.jl")
include("summaries.jl")
include("compaction.jl")
include("profile.jl")
include("host.jl")
include("chat.jl")
include("observers.jl")
include("themes.jl")
include("Web/web.jl")
include("Cloudflare/cloudflare.jl")
include("Terminal/terminal.jl")
include("Web/host.jl")

Base.include_dependency(@__DIR__)
for path in readdir(@__DIR__)
    endswith(path, ".plugin.jl") && include(path)
end
const BUILTINENTRIES = (; (entry.role => entry for entry in BUILTINPLUGINS)...)
const DEFAULTENTRIES = filter(entry -> entry.isdefault, Tuple(BUILTINPLUGINS))

include("application.jl")
