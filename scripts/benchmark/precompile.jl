using JuliaForever

function warmreply(request, emit)
    any(event -> event isa ToolsCompleted, request.history) ?
        FinalResponse("**Precompile** reply with `code`.\n\n- [Link](https://localhost)") :
        ToolRequests((ToolCall(:sum, :julia, (; code="1 + 1")),))
end

function warmcli(root)
    plugins = merge(baseplugins(; root), (; provider=warmreply, authentication=Returns(()), logging=JuliaForever.RunLog(joinpath(root, "events.jsonl"))))
    commands = """
    {"id":1,"type":"get_state"}
    {"id":2,"type":"prompt","message":"Precompile submission"}
    """
    for mode in (:exec, :json, :rpc)
        host = JuliaForever.clihost(mode; root, path=nothing, env=Dict{String,String}(), plugins)
        launchcli(host, Val(mode), mode === :rpc ? () : ("Precompile submission",); input=IOBuffer(commands), output=devnull)
    end
end

function warmterminal(root; web)
    plugins = merge(baseplugins(; root), (; provider=warmreply, authentication=Returns(())))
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
    withenv("XDG_STATE_HOME" => directory, "TACHIKOMA_WIN_CONSOLE_INPUT" => "0") do
        cd(mktempdir(directory)) do
            host = JuliaForever.apphost(; path=joinpath(pwd(), "preferences.toml"), saved=(; intro=(; enabled=false)))
            JuliaForever.appterminal(host; launch=JuliaForever.Terminal)
            close(host)
        end
        warmcli(mktempdir(directory))
        close(warmterminal(mktempdir(directory); web=false))
        root = mktempdir(directory)
        host = warmterminal(root; web=true)
        JuliaForever.appterminal(host; io=devnull, input=IOBuffer("/quit\r"), tty_size=(rows=36, cols=120), on_incident=nothing)
        close(host)

        # Reopen the journal through the standalone command's preferences path, without publishing it.
        precompile(JuliaForever.appcommand, (Val{:web}, Tuple{}))
        precompile(JuliaForever.appcommand, (Val{:web}, Tuple{String}))
        defaults = JuliaForever.DEFAULTS
        protocol = Symbol(defaults.app.protocol)
        path = joinpath(root, "preferences.toml")
        performance = (; web_response_ms=defaults.performance.request_seconds * 1000)
        for enabled in (false, true)
            web = enabled ? (; https_origin="https://localhost", proxy_port=0) : (;)
            JuliaForever.saveapppreferences(path, protocol, (; model=defaults.app.models[protocol], defaults.theme, performance, web, cloudflare=(; enabled)))
            host = JuliaForever.apphost(; root, path)
            server = JuliaForever.appweb(host; port=0)
            try
                url = JuliaForever.weburl(server)
                JuliaForever.HTTP.get(url * "/")
                JuliaForever.HTTP.get(url * "/app.js")
                JuliaForever.HTTP.get(url * "/notebook", ["Accept-Encoding" => "gzip"])
                headers = ["X-JuliaForever-Session" => string(hoststate(host).active)]
                JuliaForever.HTTP.post(url * "/notebook", headers, """{"edits":[],"revisions":{}}""")
                JuliaForever.HTTP.post(url * "/runs", headers, "/new")
                JuliaForever.HTTP.get(url * "/view?revision=0", ["Accept-Encoding" => "gzip"])
                JuliaForever.HTTP.get(url * "/view", headers)
            finally
                close(server)
                close(host)
            end
        end
    end
end
