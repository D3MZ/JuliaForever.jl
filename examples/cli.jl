using JuliaForever5

agent = Agent()
host = Host(agent)
wait(agent.plugins.cli(text -> submit(host, text); events=host.events))
