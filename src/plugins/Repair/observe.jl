observeapp(root, samples) = observeapp((host, url, observations) -> observations, root, samples)

function observeapp(record, root, samples)
    options, terminal = DEFAULTS.performance, DEFAULTS.terminal
    size = (options.replay_columns, options.replay_rows)
    replay() = replaychat(terminal.slice_events, size, terminal.fps, options.replay_notices)
    replay()
    marker = string(uuid4())
    provider = (request, emit) -> FinalResponse(marker)
    plugins = merge(baseplugins(; root, directory=root), (; provider, authentication=Returns(())))
    saved = (codex=(enabled=false,), cloudflare=(enabled=false,), fast=(model="",), pricing=(enabled=false,))
    host = apphost(; path=nothing, root, directory=root, repair=nothing, plugins, saved)
    server = serveweb(host; port=0)
    try
        wait(submit(host, UserMessage("Julia Forever")))
        url = weburl(server)
        HTTP.get(url * "/")
        HTTP.get(url * "/app.js")
        HTTP.get(url * "/view?notebook=true")
        view() = HTTP.get(url * "/view")
        view()
        observations = map(1:samples) do _
            score = replay()
            started = time_ns()
            response = view()
            duration = time_ns() - started
            result = JSON.parse(response.body)
            correct = result["active"] == string(hoststate(host).active) && !result["running"] && occursin(marker, JSON.json(result["timeline"]))
            (; terminal=score, web_ns=duration, correct)
        end
        record(host, url, observations)
    finally
        stopweb(server)
        close(host)
    end
end

function healthy(samples, options)
    all(samples) do sample
        sample.correct && !sample.terminal.lagged && 0 < sample.terminal.p95_ns <= 10^9 ÷ DEFAULTS.terminal.fps &&
            0 < sample.web_ns <= options.web_response_ms * 10^6
    end
end

function appcommand(::Val{Symbol("--observe")}, arguments::Tuple{AbstractString})
    options = DEFAULTS.performance
    samples = mktempdir(root -> observeapp(root, options.canary_samples))
    save!(only(arguments), samples)
    JSON.print(stdout, samples)
    Int(!healthy(samples, options))
end
