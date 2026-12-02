export Event, Action, UserMessage, ToolCall, ToolRequests, ToolResult, ToolsCompleted, FinalResponse, Infer, ExecuteTools, StreamDelta, ContextChanged
export Session, appendhistory, nextactions, fork, compact, Commit, restore, Notice, ToolSpec, Invocation, SpawnIntent, ResultIntent, StatusIntent
export AgentSpec, Run, RunHandle, spawnrun, swarm, stop!, PluginRegistry, pluginprofile, pluginvalues, updateplugins!, execute, perform
export Model, Authentication, authheaders, provider, requestbody, requesturl, responseevent, streamresponse, streamdeltas
export openaiprofile, openrouterprofile, codexprofile
export context, contexthistory, spawnplan, usage, limits, toolplan, toolcatalog, basetools, FileTools, ShellTools, CodeMode
export Journal, MemoryJournal, Skill, discoverskills, loadskills, configuration, readconfig, baseplugins, defaultsettings, configuredagent, terminalactivityprofile
export Host, hoststate, activesession, install!, submit, command, commandcompletions, keybindings, keycommand, terminalview, plainview, jsonview, TerminalModel, launchterminal, launchcli, serveweb, terminalbuffer, renderterminal

export ComponentController, componentcatalog, setcomponent!, webstate
export subscribe, unsubscribe!

for plugin in (
    :protocol, :policy, :registry, :runner, :context, :spawn, :usage, :limits,
    :tools, :files, :shell, :code, :journal, :logging, :skills, :configuration,
    :provider, :authentication, :commands, :keybindings, :presentation, :chatgpt_auth, :responses, :chatgpt, :codex, :codex_media, :terminal_voice,
    :summaries, :terminal_usage, :terminal_activity, :terminal_display, :terminal, :cli, :web, :profile, :host, :observers, :terminal_workspace, :catalogue, :application,
)
    include("$plugin.jl")
end
