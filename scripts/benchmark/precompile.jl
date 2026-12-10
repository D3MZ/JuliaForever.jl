# Exercise the real default profile and rendering path before app compilation.
using JuliaForever5

mktempdir() do directory
    # Compile the actual Enter-to-provider path without reading a user's
    # credentials or making a network request.
    withenv("XDG_STATE_HOME" => directory) do
        host = JuliaForever5.apphost(; path=nothing, env=Dict{String,String}(), root=directory)
        output = IOBuffer()
        input = IOBuffer("/settings model\r\r\e[27u\e[27u/settings thinking\r\r\e[27u\e[27u/fastmodel\r\e[27u/agents\r\e[27uPrecompile submission\r/quit\r")
        JuliaForever5.appterminal(host; io=output, input, tty_size=(rows=36, cols=120))
        @assert occursin("[main]", String(take!(output)))
        state = hoststate(host)
        message = only(JuliaForever5.messageids(state.sessions.main))
        @assert last(fetch(state.runs[message]).history) isa JuliaForever5.ChatGPTFailure
        server = serveweb(host; port=0)
        try
            url = "http://127.0.0.1:$(JuliaForever5.HTTP.port(server))"
            JuliaForever5.HTTP.get(url * "/")
            JuliaForever5.HTTP.get(url * "/view")
        finally
            close(server)
        end
        close(host.events)
    end
end
