using JuliaForever

function warmreply(request, emit)
    emit(StreamDelta(:text, "**Precompile**"))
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
        host = JuliaForever.clihost(mode; root, path=nothing, env=Dict("XDG_DATA_HOME" => ENV["XDG_DATA_HOME"]), plugins)
        launchcli(host, Val(mode), mode === :rpc ? () : ("Precompile submission",); input=IOBuffer(commands), output=devnull)
    end
end

function warmterminal(root; web)
    plugins = merge(baseplugins(; root), (; provider=warmreply, authentication=Returns(())))
    saved = (; web=(; enabled=web), fast=(; model=""))
    load = () -> JuliaForever.apphost(; path=joinpath(root, "preferences.toml"), env=Dict("XDG_DATA_HOME" => ENV["XDG_DATA_HOME"]), root, plugins, saved, repair=nothing)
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
            precompile(JuliaForever.relay!, (typeof(model), JuliaForever.MouseEvent))
            settings = JuliaForever.settings(model.submit.x)
            catalogue = JuliaForever.ModelCatalogue([JuliaForever.ModelEntry(settings.model.model)])
            model.catalogues[JuliaForever.modelroute(settings)] = catalogue
            write(input, " /settings model\r\r\e[27u\e[27u/settings thinking\r\r\e[27u\e[27u/fastmodel\r\e[27u/agents\r\e[27u")
            write(input, "\e[200~Precompile submission\e[201~\x1a\x19\e[1;2D\e[C\r")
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

# Reopen a priced turn with a finished worker: it has no live handle or
# projection and must be reconstructed from the same records as a user chat.
function warmarchive!(host)
    state = hoststate(host)
    journal = state.agent.journal
    child = Session(Symbol(JuliaForever.uuid4()))
    answer = FinalResponse("""
    ## ~~Draft~~ **Result**

    | File | Size |
    | --- | --- |
    | `sample` | < 2 KB |

    ```visual
    {"type":"bars","title":"Files","max":2,"unit":"","rows":[["Read",1]]}
    ```
    ```visual
    {"type":"bars","title":"Size","max":2,"unit":"KB","rows":[["Read",1.5]]}
    ```
    """; native=(; usd=one(JuliaForever.USD)))
    journal(:append, Commit(child.id, child, (UserMessage("Read the directory"), answer)))
    worker = JuliaForever.runresult(child.id, child.id, true, answer)
    call = ToolCall(:listing, :shell, (; command="pwd", timeout=1, image=nothing, images=nothing))
    listing = JuliaForever.ShellOutput("Workspace", nothing, 0, 0)
    result = ToolResult(call.id, JuliaForever.Output(write(journal.objects, listing), listing))
    prompt = JuliaForever.ChatMessage(UserMessage("Review this workspace"))
    events = (prompt.input, ToolRequests((call,)), ToolsCompleted((result,)), JuliaForever.ActionResult(:worker, worker), answer)
    turn = JuliaForever.recordmessage!(host, state.sessions[state.active], state.agent, prompt, events)
    "/tool/$(turn.id)/$(only(keys(JuliaForever.transcript(turn).cards)))"
end

function warmfrontend(path)
    host = JuliaForever.apphost(; path)
    model = JuliaForever.appterminal(host; launch=JuliaForever.Terminal)
    terminal = JuliaForever.settings(host).terminal
    options = (; terminal.fps)
    # The registry chooses the frontend dynamically; injected replay I/O changes the keyword signature.
    launch = (; model.bindings, model.events, model.web, describe=nothing, activity_style=Symbol(terminal.activity_style), model.mouse, model.performance.slice_events)
    initial = JuliaForever.terminalview(JuliaForever.activesession(host))
    precompile(merge, (typeof(launch), typeof(pairs(options))))
    precompile(Core.kwcall, (typeof(merge(launch, options)), typeof(JuliaForever.launchterminal), typeof(model.submit), typeof(initial)))
    precompile(Core.kwcall, (typeof(options), typeof(JuliaForever.appterminal), typeof(host)))
    size = @NamedTuple{rows::Int, cols::Int}
    tty = @NamedTuple{io::IOStream, input::Base.TTY, tty_size::size, on_terminal::Nothing, on_stdout::typeof(identity), on_stderr::typeof(identity), fps::typeof(options.fps)}
    intro = JuliaForever.appintro(path, JuliaForever.IntroSettings())
    for frontend in (model, intro)
        precompile(Core.kwcall, (tty, typeof(JuliaForever.runterminal), typeof(frontend)))
        precompile(JuliaForever.frames!, (typeof(frontend), JuliaForever.Tachikoma.Terminal, UInt64, Base.TTY, typeof(Ref(false))))
        precompile(Core.kwcall, (typeof(options), typeof(JuliaForever.terminalapp), typeof(frontend)))
    end
    precompile(Base.start_reading, (Base.TTY,))
    precompile(bytesavailable, (Base.TTY,))
    precompile(read, (Base.TTY, Type{UInt8}))
    precompile(JuliaForever.Tachikoma.set_size!, (JuliaForever.Tachikoma.Terminal, size))
    close(host)
end

function warmstart()
    path = joinpath(pwd(), "preferences.toml")
    defaults = JuliaForever.DEFAULTS
    options = defaults.performance
    size = (rows=options.replay_rows, cols=options.replay_columns)
    run(keys) = JuliaForever.appterminal(; path, io=devnull, input=IOBuffer(keys), tty_size=size, on_incident=nothing)
    # A fresh installation has no preferences or optional executables.
    withenv("PATH" => "") do
        run("\x03")
        run("a\x7f\e[200~b\e[201~\x7f/quit\r")
        write(path, "[intro]\nenabled = false\n")
        warmfrontend(path)
        run("a\x7f/quit\r")
    end
    warmfrontend(path)
    open(path, "a") do io
        println(io, "[cloudflare]\nenabled = false")
    end
    withenv("JULIAFOREVER_MODEL" => defaults.app.models[Symbol(defaults.app.protocol)].model) do
        run("/quit\r")
    end
end

mktempdir() do directory
    withenv("XDG_STATE_HOME" => directory, "XDG_DATA_HOME" => directory, "TACHIKOMA_WIN_CONSOLE_INPUT" => "0") do
        withenv("JF_REPAIR" => "1") do
            cd(warmstart, mktempdir(directory))
        end
        JuliaForever.warmnotebooks(directory)
        warmcli(mktempdir(directory))
        close(warmterminal(mktempdir(directory); web=false))
        root = mktempdir(directory)
        host = warmterminal(root; web=true)
        detail = warmarchive!(host)
        # Restore plain and attachment-only conversations separately; mixed turn arrays specialize differently.
        submit(host, "/new")
        icon = JuliaForever.store(hoststate(host).agent.plugins.assets, "icon.png", JuliaForever.WEBASSETS["icon-192.png"].content)
        wait(submit(host, UserMessage(AttachedMessage("Describe this icon", [icon]))))
        JuliaForever.appterminal(host; io=devnull, input=IOBuffer("/quit\r"), tty_size=(rows=36, cols=120), on_incident=nothing)
        close(host)

        # Reopen the journal through the standalone command's preferences path, without publishing it.
        precompile(JuliaForever.appcommand, (Val{:web}, Tuple{}))
        precompile(JuliaForever.appcommand, (Val{:web}, Tuple{String}))
        defaults = JuliaForever.DEFAULTS
        protocol = Symbol(defaults.app.protocol)
        path = joinpath(root, "preferences.toml")
        performance = (; background_repair=false, web_response_ms=defaults.performance.request_seconds * 1000)
        # Exercise production submission and journaling without starting model inference.
        limits = (; turns=zero(defaults.limits.turns))
        programs = ENV["PATH"]
        for (enabled, repair, binaries) in ((false, nothing, programs), (false, true, ""), (false, true, programs), (true, true, programs))
            web = enabled ? (; https_origin="https://localhost", proxy_port=0) : (;)
            JuliaForever.saveapppreferences(path, protocol, (; model=defaults.app.models[protocol], defaults.theme, performance, limits, web, cloudflare=(; enabled)))
            host = withenv("PATH" => binaries) do
                JuliaForever.apphost(; root, path, repair)
            end
            server = JuliaForever.appweb(host; port=0)
            try
                url = JuliaForever.weburl(server)
                headers = JuliaForever.warmweb(url, hoststate(host).active)
                JuliaForever.HTTP.get(url * detail, headers)
                updates = url * "/view/0?revision=0&presence=0&wait=true&turns=true"
                response = JuliaForever.HTTP.post(url * "/runs", [headers; "Content-Type" => "application/json"], """{"text":"Precompile submission","edits":[]}""")
                id = Symbol(JuliaForever.JSON.parse(response.body)["run"])
                wait(JuliaForever.latest(hoststate(host), id))
                JuliaForever.HTTP.get(updates, headers)
                JuliaForever.HTTP.get(url * "/view?revision=0&presence=0", headers)
                JuliaForever.HTTP.post(url * "/runs", headers, "/new")
            finally
                close(server)
                close(host)
            end
        end
    end
end
