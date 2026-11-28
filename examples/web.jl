using JuliaForever5

agent = AgentSpec()
host = Host(agent)
server = agent.plugins.web(text -> submit(host, text); host="127.0.0.1", port=8080, events=host.events)
println("http://127.0.0.1:8080")
wait(server)
