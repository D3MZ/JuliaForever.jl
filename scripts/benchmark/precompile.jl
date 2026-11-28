# Exercise the real default profile and rendering path before app compilation.
using JuliaForever5

mktempdir() do directory
    agent = AgentSpec(; plugins=baseplugins(; root=directory))
    host = Host(agent)
    bindings = agent.plugins.keybindings(agent.settings.keys)
    model = TerminalModel(text -> submit(host, text), activesession(host); bindings, events=host.events)
    terminalbuffer(model; width=120, height=36)
end
