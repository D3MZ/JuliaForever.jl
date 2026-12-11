const Codex = Val{:codex}

defaultendpoint(::Codex) = ""
requesturl(::Codex, _) = "https://chatgpt.com/backend-api/codex/responses"
credentialname(::Codex) = ""
authheaders(::Codex, ::Authentication) = ()

struct CodexError <: Exception
    message::String
end
Base.showerror(io::IO, error::CodexError) = print(io, error.message)

function opencodex()
    executable = Sys.which("codex")
    executable === nothing && throw(CodexError("Install the Codex CLI and run `codex login` with ChatGPT."))
    command = `$executable app-server --listen stdio:// -c analytics.enabled=false`
    open(pipeline(ignorestatus(command); stderr=devnull), "r+")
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
    found = iterate(events)
    found === nothing && throw(CodexError("Codex disconnected during $method."))
    event = first(found)
    haskey(event, :result) || throw(CodexError("Codex rejected $method. Check that Codex CLI is up to date."))
    event.result
end

function initializecodex(process)
    clientInfo = (name="julia_forever", title="Julia Forever", version="0.1.0")
    codexrpc(process, 1, "initialize", (; clientInfo))
    codexsend(process, (method="initialized",))
end

function withcodex(operation; message)
    process = opencodex()
    timer = Timer(_ -> killprocess(process), 15)
    try
        initializecodex(process)
        operation(process)
    catch error
        error isa Union{CodexError,InterruptException} && rethrow()
        throw(CodexError(message))
    finally
        close(timer)
        killprocess(process)
        close(process)
    end
end

function codexcredential(; refreshToken=false)
    withcodex(; message="Could not use the Codex CLI sign-in. Run `codex login status` to check it.") do process
        result = codexrpc(process, 2, "getAuthStatus", (; includeToken=true, refreshToken))
        access = get(result, :authToken, nothing)
        get(result, :authMethod, nothing) == "chatgpt" && usablebearer(access) || throw(CodexError("Run `codex login` and sign in with ChatGPT."))
        access
    end
end

function codexmodels()
    withcodex(; message="Could not load the Codex model list. Check `codex login status`.") do process
        entries = ModelEntry[]
        cursor, id = nothing, 2
        while true
            page = codexrpc(process, id, "model/list", (; cursor, includeHidden=false))
            for row in page.data
                ismodelid(get(row, :model, nothing)) || continue
                levels = modelefforts(get(row, :supportedReasoningEfforts, nothing), level -> get(level, :reasoningEffort, nothing))
                push!(entries, ModelEntry(row.model, levels, advertisedeffort(get(row, :defaultReasoningEffort, nothing))))
            end
            cursor = get(page, :nextCursor, nothing)
            cursor === nothing && break
            id += 1
        end
        ModelCatalogue(unique!(entry -> entry.id, entries), isempty(entries) ? "No models advertised by Codex." : "")
    end
end

function modelcatalogue(::Codex, agent)
    root = get(ENV, "CODEX_HOME", joinpath(homedir(), ".codex"))
    path = joinpath(root, "auth.json")
    account = catalogueio(() -> JSON.parsefile(path)["tokens"]["account_id"])
    scope = (:codex, root, Sys.which("codex"), something(account, mtime(path)), mtime(joinpath(root, "config.toml")))
    cachedcatalogue(codexmodels, cataloguepolicy(agent.settings), scope)
end

provider(::Codex, request, emit) = isempty(request.model.endpoint) ? codexresponse(request, emit) : ChatGPTFailure("Custom endpoints are not supported in Codex mode.")

function codexresponse(request, emit)
    try
        headers(access) = (bearerheaders(access)..., "originator" => "julia_forever")
        reply = responsesstream(request, emit, headers(codexcredential()))
        reply === :unauthorized && (reply = responsesstream(request, emit, headers(codexcredential(; refreshToken=true))))
        reply === :unauthorized ? ChatGPTFailure("Codex authorization failed. Run `codex login` again.") : reply
    catch error
        error isa CodexError || rethrow()
        ChatGPTFailure(error.message)
    end
end

modelcatalogueerror(error::CodexError) = ModelCatalogue(error.message)

include("media.jl")
