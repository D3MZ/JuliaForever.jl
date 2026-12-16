const Codex = Val{:codex}

defaultendpoint(::Codex) = ""
requesturl(::Codex, _) = "https://chatgpt.com/backend-api/codex/responses"
credentialname(::Codex) = ""
authheaders(::Codex, ::Authentication) = ()

function opencodex()
    command = `codex app-server --listen stdio:// -c analytics.enabled=false`
    open(pipeline(command; stderr=devnull), "r+")
end

function killprocess(process)
    process_running(process) && kill(process)
    process
end

function codexsend(process, packet)
    println(process, JSON.json(packet))
    flush(process)
    process
end

function codexrpc(process, id, method, params)
    codexsend(process, (; id, method, params))
    events = Iterators.filter(event -> get(event, :id, nothing) == id, (jsoninput(line) for line in eachline(process)))
    first(events).result
end

function initializecodex(process)
    clientInfo = (name="julia_forever", title="Julia Forever", version="0.1.0")
    codexrpc(process, 1, "initialize", (; clientInfo))
    codexsend(process, (method="initialized",))
end

function withcodex(operation)
    process = opencodex()
    timer = Timer(_ -> killprocess(process), 15)
    try
        initializecodex(process)
        operation(process)
    finally
        close(timer)
        killprocess(process)
        close(process)
    end
end

function codexcredential(; refreshToken=false)
    withcodex() do process
        result = codexrpc(process, 2, "getAuthStatus", (; includeToken=true, refreshToken))
        result.authToken
    end
end

function codexmodels()
    withcodex() do process
        entries = ModelEntry[]
        cursor, id = nothing, 2
        while id == 2 || !isnothing(cursor)
            page = codexrpc(process, id, "model/list", (; cursor, includeHidden=false))
            for row in Iterators.filter(row -> ismodelid(row.model), page.data)
                levels = modelefforts(get(row, :supportedReasoningEfforts, nothing), level -> get(level, :reasoningEffort, nothing))
                push!(entries, ModelEntry(row.model, levels, advertisedeffort(get(row, :defaultReasoningEffort, nothing))))
            end
            cursor = get(page, :nextCursor, nothing)
            id += 1
        end
        ModelCatalogue(unique!(entry -> entry.id, entries), isempty(entries) ? "No models advertised by Codex." : "")
    end
end

function modelcatalogue(::Codex, agent)
    root = get(ENV, "CODEX_HOME", joinpath(homedir(), ".codex"))
    path = joinpath(root, "auth.json")
    account = JSON.parsefile(path)["tokens"]["account_id"]
    scope = (:codex, root, Sys.which("codex"), account, mtime(joinpath(root, "config.toml")))
    cachedcatalogue(codexmodels, cataloguepolicy(agent.settings), scope)
end

function provider(::Codex, request, emit)
    headers = (bearerheaders(codexcredential())..., "originator" => "julia_forever")
    responsesstream(request, emit, headers)
end

include("media.jl")
