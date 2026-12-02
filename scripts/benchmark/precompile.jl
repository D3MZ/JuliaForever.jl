# Exercise the real default profile and rendering path before app compilation.
using JuliaForever5

mktempdir() do directory
    host = JuliaForever5.apphost(; path=nothing, env=Dict{String,String}(), plugins=merge(baseplugins(; root=directory), (; logging=Returns(nothing))))
    output = IOBuffer()
    JuliaForever5.appterminal(host; io=output, input=IOBuffer("/settings\r/quit\r"), tty_size=(rows=36, cols=120))
    @assert occursin("Julia Forever", String(take!(output)))
    close(host.events)
end
