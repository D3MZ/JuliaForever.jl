using JuliaForever5

agent = AgentSpec()
host = Host(agent)
bindings = agent.plugins.keybindings(get(agent.settings, :keys, ()))
agent.plugins.terminal(Base.Fix1(submit, host), activesession(host); bindings, events=host.events)
