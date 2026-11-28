module JuliaForever5

using Components, Serialization, TOML, Logging
import HTTP, JSON

export Event, Action, UserMessage, ToolCall, ToolRequests, ToolResult, ToolsCompleted, FinalResponse, Infer, ExecuteTools, StreamDelta, ContextChanged
export Session, appendhistory, nextactions, fork, compact, Commit, restore, Notice, ToolSpec, Invocation, SpawnIntent, ResultIntent, StatusIntent
export AgentSpec, Run, RunHandle, spawnrun, swarm, stop!, Service, components, pluginvalues, execute, perform
export Model, Authentication, authheaders, provider, requestbody, requesturl, responseevent, streamresponse, streamdeltas
export context, contexthistory, spawnplan, usage, limits, toolplan, toolcatalog, basetools, FileTools, ShellTools, CodeMode
export Journal, MemoryJournal, Skill, discoverskills, loadskills, configuration, readconfig, baseplugins, defaultsettings, configuredagent
export Host, hoststate, activesession, install!, submit, command, commandcompletions, keybindings, keycommand, terminalview, plainview, jsonview, TerminalModel, launchterminal, launchcli, serveweb, terminalbuffer, renderterminal

export ComponentController, componentcatalog, setcomponent!, webstate
export subscribe, unsubscribe!

include("core.jl")
include("run.jl")
include("components.jl")
include("plugins/context.jl")
include("plugins/tools.jl")
include("plugins/storage.jl")
include("plugins/providers.jl")
include("plugins/interfaces.jl")
include("defaults.jl")
include("host.jl")
include("observers.jl")
include("webhost.jl")

end
