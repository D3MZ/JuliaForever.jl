using JuliaForever5

agent = AgentSpec()
host = Host(agent)
bindings = agent.plugins.keybindings(agent.settings.keys)
agent.plugins.terminal(text -> submit(host, text), activesession(host); bindings, events=host.events)
