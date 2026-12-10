# Exercise the real default profile and rendering path before app compilation.
using JuliaForever5

mktempdir() do directory
    # Compile the actual Enter-to-provider path without reading a user's
    # credentials or making a network request.
    withenv("XDG_STATE_HOME" => directory) do
        load = () -> JuliaForever5.apphost(; path=nothing, env=Dict{String,String}(), root=directory)
        intro = JuliaForever5.appintro(load, JuliaForever5.IntroSettings())
        intro.performance.enabled = false
        output = IOBuffer()
        input = Base.BufferStream()
        sender = @async begin
            while isopen(input) && !JuliaForever5.startable(intro, intro.phase)
                sleep(1 / 60)
            end
            if isopen(input)
                write(input, " /settings model\r\r\e[27u\e[27u/settings thinking\r\r\e[27u\e[27u/fastmodel\r\e[27u/agents\r\e[27uPrecompile submission\r/quit\r")
                flush(input)
            end
        end
        try
            JuliaForever5.terminalapp(intro; io=output, input, tty_size=(rows=36, cols=120))
        finally
            close(input)
            wait(sender)
        end
        @assert occursin("[main]", String(take!(output)))
        host = JuliaForever5.booted(intro).submit.x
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
        JuliaForever5.appterminal(host; io=devnull, input=IOBuffer("/quit\r"), tty_size=(rows=36, cols=120), on_incident=nothing)
    end
end
