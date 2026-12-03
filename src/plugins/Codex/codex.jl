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
end

function codexsend(process, packet)
    println(process, JSON.json(packet))
    flush(process)
end

function codexrpc(process, id, method, params)
    codexsend(process, (; id, method, params))
    for line in eachline(process)
        event = jsoninput(line)
        if get(event, :id, nothing) == id
            haskey(event, :result) || throw(CodexError("Codex rejected $method. Check that Codex CLI is up to date."))
            return event.result
        end
    end
    throw(CodexError("Codex disconnected during $method."))
end

function initializecodex(process)
    clientInfo = (name="julia_forever", title="Julia Forever", version="0.1.0")
    codexrpc(process, 1, "initialize", (; clientInfo))
    codexsend(process, (method="initialized",))
end

function codexcredential(; refreshToken=false)
    process = opencodex()
    timer = Timer(_ -> killprocess(process), 15)
    try
        initializecodex(process)
        result = codexrpc(process, 2, "getAuthStatus", (; includeToken=true, refreshToken))
        access = get(result, :authToken, nothing)
        get(result, :authMethod, nothing) == "chatgpt" && usablebearer(access) || throw(CodexError("Run `codex login` and sign in with ChatGPT."))
        access
    catch error
        error isa Union{CodexError,InterruptException} && rethrow()
        throw(CodexError("Could not use the Codex CLI sign-in. Run `codex login status` to check it."))
    finally
        close(timer)
        killprocess(process)
        close(process)
    end
end

function provider(::Codex, request, emit)
    isempty(request.model.endpoint) || return ChatGPTFailure("Custom endpoints are not supported in Codex mode.")
    try
        headers(access) = ("Authorization" => "Bearer $access", "originator" => "julia_forever")
        reply = responsesstream(request, emit, headers(codexcredential()))
        reply === :unauthorized || return reply
        reply = responsesstream(request, emit, headers(codexcredential(; refreshToken=true)))
        reply === :unauthorized ? ChatGPTFailure("Codex authorization failed. Run `codex login` again.") : reply
    catch error
        error isa CodexError || rethrow()
        ChatGPTFailure(error.message)
    end
end

include("media.jl")
