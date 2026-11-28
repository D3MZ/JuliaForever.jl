using JuliaForever5

agent = AgentSpec()
host = Host(agent)
server = serveweb(host; host="127.0.0.1", port=8080)
println("http://127.0.0.1:8080")
wait(server)
