using JuliaForever

function warmterminal(root; web)
    plugins = merge(baseplugins(; root), (; provider=Returns(FinalResponse("Precompile reply")), authentication=Returns(())))
    saved = (; web=(; enabled=web), fast=(; model=""))
    load = () -> JuliaForever.apphost(; path=joinpath(root, "preferences.toml"), env=Dict{String,String}(), root, plugins, saved, repair=nothing)
    intro = JuliaForever.appintro(load, JuliaForever.IntroSettings())
    intro.performance.enabled = false
    output, input = IOBuffer(), Base.BufferStream()
    interval = inv(JuliaForever.DEFAULTS.terminal.fps)
    sender = @async begin
        while isopen(input) && !JuliaForever.startable(intro, intro.phase)
            sleep(interval)
        end
        if isopen(input)
            model = JuliaForever.booted(intro)
            settings = JuliaForever.settings(model.submit.x)
            catalogue = JuliaForever.ModelCatalogue([JuliaForever.ModelEntry(settings.model.model)])
            model.catalogues[JuliaForever.modelroute(settings)] = catalogue
            write(input, " /settings model\r\r\e[27u\e[27u/settings thinking\r\r\e[27u\e[27u/fastmodel\r\e[27u/agents\r\e[27uPrecompile submission\r")
            flush(input)
            while isopen(input) && model.submission === nothing
                sleep(interval)
            end
            if isopen(input)
                wait(model.submission)
                write(input, "/quit\r")
                flush(input)
            end
        end
    end
    try
        JuliaForever.terminalapp(intro; io=output, input, tty_size=(rows=36, cols=120))
    finally
        close(input)
        wait(sender)
    end
    host = JuliaForever.booted(intro).submit.x
    state = hoststate(host)
    wait(last(state.runs[only(JuliaForever.messageids(state.sessions[:main]))]))
    host
end

mktempdir() do directory
    withenv("XDG_STATE_HOME" => directory) do
        cd(mktempdir(directory)) do
            host = JuliaForever.apphost(; path=joinpath(pwd(), "preferences.toml"), saved=(; intro=(; enabled=false)))
            JuliaForever.appterminal(host; launch=JuliaForever.Terminal)
            close(host)
        end
        close(warmterminal(mktempdir(directory); web=false))
        host = warmterminal(mktempdir(directory); web=true)
        server = serveweb(host; port=0)
        try
            url = "http://127.0.0.1:$(JuliaForever.HTTP.port(server))"
            JuliaForever.HTTP.get(url * "/")
            JuliaForever.HTTP.get(url * "/view")
            JuliaForever.HTTP.get(url * "/view?revision=0", ["X-JuliaForever-Session" => string(hoststate(host).active), "Accept-Encoding" => "gzip"])
        finally
            close(server)
        end
        JuliaForever.appterminal(host; io=devnull, input=IOBuffer("/quit\r"), tty_size=(rows=36, cols=120), on_incident=nothing)
        close(host)
    end
end
