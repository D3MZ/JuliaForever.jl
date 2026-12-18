using PrecompileTools: @compile_workload

function warmresponse(parts, stream)
    HTTP.startread(stream)
    read(stream)
    HTTP.setstatus(stream, 200)
    HTTP.setheader(stream, "Content-Type", "text/event-stream")
    for part in parts
        write(stream, "data: $part\n\n")
    end
end

function warmweb(url, session)
    client = uuid4()
    headers = ["X-JuliaForever-Session" => string(session), "X-JF-Client" => string(client)]
    HTTP.get(url * "/")
    HTTP.get(url * "/app.js")
    HTTP.get(url * "/worker.js")
    HTTP.get(url * "/notebook", [headers; "Accept-Encoding" => "gzip"])
    HTTP.get(url * "/view?revision=0&presence=0", [headers; "Accept-Encoding" => "gzip"])
    edit = Inscription(uuid4(), "", String[], "Peer", "", 1, client, false, nothing)
    HTTP.post(url * "/notebook", headers, JSON.json(NotebookBatch([edit], Dict{String,String}())))
    HTTP.post(url * "/caret", headers, JSON.json(string(edit.id, ":1")))
    HTTP.post(url * "/markdown", headers, "**Precompile**")
    HTTP.get(url * "/view/0?revision=0&presence=0&wait=true&turns=true", headers)
    headers
end

function warmeditor(url, parts, model, monitor, input)
    fps = DEFAULTS.terminal.fps
    waitframe(monitor, input, 1, fps)
    headers = warmweb(url, model.selected)
    write(input, "A\e[200~ **draft** 東京\e[201~\x1a\x19\e[1;2D\e[C\e[H\e[F\e[13;2u\x7f")
    waitframe(monitor, input, monitor.frame + 1, fps)
    write(input, "\e[<0;3;2M\e[<32;6;2M\e[<0;6;2m\e[F\r")
    waitframe(monitor, input, monitor.frame + 1, fps)
    wait(model.submission)
    host = model.submit.x
    state = hoststate(host)
    id = only(messageids(state.sessions[model.selected]))

    # Let the browser observe the active turn, its deltas and the committed reply separately.
    view(cursor, revision) = JSON.parse(HTTP.get("$url/view/$cursor?wait=true&turns=true&revision=$revision", headers).body)
    page = view(0, 0)
    for (type, delta) in (("response.reasoning_summary_text.delta", "Draft"), ("response.output_text.delta", "Pre"), ("response.output_text.delta", "compile"))
        put!(parts, JSON.json((; type, delta)))
        page = view(page["cursor"], page["revision"])
        waitframe(monitor, input, monitor.frame + 1, fps)
    end
    item = (type="message", content=((type="output_text", text="Precompile"),))
    response = (model="local", output=(item,), usage=(input_tokens=1, output_tokens=1, cost=one(USD)))
    put!(parts, JSON.json((; type="response.completed", response)))
    close(parts)
    session = fetch(latest(state, id))
    page = view(page["cursor"], page["revision"])
    waitframe(monitor, input, monitor.frame + 1, fps)

    # Replay tool cards and estimated usage without executing code or requesting a tool label.
    source = step(session.history)
    native = merge(source.native, (; usd=nothing, estimate=one(USD)))
    call = ToolCall(:sum, :julia, (; code="1 + 1", display=false))
    result = ToolResult(call.id, Output(state.agent.objects, 2, resultbudget(state.agent.settings)))
    request = ToolRequests((call,); usage=source.usage, native)
    reply = FinalResponse(source.content; usage=source.usage, native)
    send(kind, value) = publishhost!(host, routed(Notice(id, id, kind, value), model.selected))
    for event in (request, ToolsCompleted((result,)), reply)
        commit = Commit(id, session, (event,))
        session = restore(commit)
        send(:commit, commit)
        waitframe(monitor, input, monitor.frame + 1, fps)
        send(:usage, usage(state.agent, session.history))
        for tool in eventcalls(event)
            send(:tool_label, (length(session.history), tool, "Sum"))
        end
        page = view(page["cursor"], page["revision"])
        waitframe(monitor, input, monitor.frame + 1, fps)
    end
    HTTP.get(url * "/view?revision=0&presence=0", [headers; "Accept-Encoding" => "gzip"])
end

function warmnotebook(root, endpoint, parts; path, repair, web)
    options = DEFAULTS.performance
    performance = (; background_repair=false, web_response_ms=options.request_seconds * 1000)
    provider = (; protocol=:openai, model="local", endpoint)
    saved = (; model=provider, performance, authentication=(; protocol=:none), web=(; enabled=web), cloudflare=(; enabled=false), codex=(; enabled=false))
    host = apphost(; path, root, env=Dict("XDG_STATE_HOME" => root, "XDG_DATA_HOME" => root), saved, repair)
    try
        model = appterminal(host; launch=Terminal)
        precompile(relay!, (typeof(model), MouseEvent))
        precompile(relay!, (typeof(model), KeyEvent))
        server = web ? fetch(startweb!(model.web, model).task) : serveweb(host; port=0)
        try
            size = (options.replay_columns, options.replay_rows)
            replayterminal(model, size, DEFAULTS.terminal.fps) do terminal, monitor, input
                warmeditor(weburl(server), parts, terminal, monitor, input)
            end
        finally
            stopweb(server)
        end
    finally
        close(host)
    end
end

function warmnotebook(root; options...)
    parts = Channel{String}(Inf)
    server = HTTP.listen!(Fix1(warmresponse, parts), "127.0.0.1", 0)
    try
        warmnotebook(root, weburl(server), parts; options...)
    finally
        close(parts)
        stopweb(server)
    end
end

function warmnotebooks(directory)
    precompile(paste!, (IOBuffer, Base.TTY))
    precompile(hassaved, (ChatGPT,))
    warmnotebook(mktempdir(directory); path=nothing, repair=nothing, web=false)
    warmnotebook(mktempdir(directory); path=joinpath(directory, "preferences.toml"), repair=true, web=true)
end

# PackageCompiler traces the same interactions separately for its system image.
@compile_workload begin
    mktempdir() do directory
        withenv("XDG_STATE_HOME" => directory, "TACHIKOMA_WIN_CONSOLE_INPUT" => "0") do
            warmnotebooks(directory)
        end
    end
end
