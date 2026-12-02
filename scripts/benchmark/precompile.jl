# Exercise the real default profile and rendering path before app compilation.
using JuliaForever5

mktempdir() do directory
    agent = AgentSpec(; plugins=baseplugins(; root=directory))
    host = Host(agent)
    bindings = agent.plugins.keybindings(agent.settings.keys)
    dispatch, output = Base.Fix1(submit, host), IOBuffer()
    launchterminal(dispatch, activesession(host); bindings, events=host.events, io=output, input=IOBuffer("/quit\r"), tty_size=(rows=36, cols=120))
    @assert occursin("Julia Forever", String(take!(output)))
    close(host.events)
end
