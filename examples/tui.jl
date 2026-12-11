using JuliaForever5

agent = Agent()
host = Host(agent)
bindings = agent.plugins.keybindings(get(agent.settings, :keys, ()))
agent.plugins.terminal(Base.Fix1(submit, host), activesession(host); bindings, events=host.events)
