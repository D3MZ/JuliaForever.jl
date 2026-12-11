using JuliaForever

mktempdir() do directory

    withenv("XDG_STATE_HOME" => directory) do
        load = () -> JuliaForever.apphost(; path=nothing, env=Dict{String,String}(), root=directory)
        intro = JuliaForever.appintro(load, JuliaForever.IntroSettings())
        intro.performance.enabled = false
        output = IOBuffer()
        input = Base.BufferStream()
        sender = @async begin
            while isopen(input) && !JuliaForever.startable(intro, intro.phase)
                sleep(1 / 60)
            end
            if isopen(input)
                write(input, " /settings model\r\r\e[27u\e[27u/settings thinking\r\r\e[27u\e[27u/fastmodel\r\e[27u/agents\r\e[27uPrecompile submission\r/quit\r")
                flush(input)
            end
        end
        try
            JuliaForever.terminalapp(intro; io=output, input, tty_size=(rows=36, cols=120))
        finally
            close(input)
            wait(sender)
        end
        @assert occursin("[main]", String(take!(output)))
        host = JuliaForever.booted(intro).submit.x
        state = hoststate(host)
        message = only(JuliaForever.messageids(state.sessions.main))
        @assert last(fetch(state.runs[message]).history) isa JuliaForever.ChatGPTFailure
        server = serveweb(host; port=0)
        try
            url = "http://127.0.0.1:$(JuliaForever.HTTP.port(server))"
            JuliaForever.HTTP.get(url * "/")
            JuliaForever.HTTP.get(url * "/view")
        finally
            close(server)
        end
        close(host.events)
        JuliaForever.appterminal(host; io=devnull, input=IOBuffer("/quit\r"), tty_size=(rows=36, cols=120), on_incident=nothing)
    end
end
