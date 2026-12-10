# These routes share a wire format, not credentials or opaque reasoning state.
const NativeResponses = Union{Val{:openai},Val{:openrouter},ChatGPT,Codex}

Base.@kwdef struct ResponseSettings
    connect_timeout_seconds::Int = 10
    read_idle_timeout_seconds::Int = 120
    request_timeout_seconds::Int = 0
end

responseconfig(values::NamedTuple) = responseconfig(ResponseSettings(; values...))
function responseconfig(settings::ResponseSettings)
    min(settings.connect_timeout_seconds, settings.read_idle_timeout_seconds, settings.request_timeout_seconds) >= 0 || throw(ArgumentError("Responses timeouts must be nonnegative seconds (zero disables the timeout)."))
    settings
end

supportsreasoning(model::Model) = Val(model.protocol) isa NativeResponses

subscriptionmodelid(model) = replace(model, r"^openai/" => "")
subscription(::Val) = false
subscription(::Union{ChatGPT,Codex}) = true
subscription(model::Model) = subscription(Val(model.protocol))

defaultendpoint(::Val{:openai}) = "https://api.openai.com/v1"
defaultendpoint(::Val{:openrouter}) = "https://openrouter.ai/api/v1"
requesturl(::Union{Val{:openai},Val{:openrouter}}, model) = rstrip(model.endpoint, '/') * "/responses"
credentialname(::Val{:openai}) = "OPENAI_API_KEY"
credentialname(::Val{:openrouter}) = "OPENROUTER_API_KEY"
authheaders(::Union{Val{:openai},Val{:openrouter}}, token::String) = ("Authorization" => "Bearer $token",)
responseoptions(::Val, thinking) = thinking == "off" ? (;) : (reasoning=(effort=thinking,),)
responseoptions(::Union{ChatGPT,Codex}, thinking) = thinking == "off" ? (;) : (reasoning=(effort=thinking, summary="auto"),)
responseinstructions(::Val, system, input) = (; instructions=system, input)
responseinstructions(::ChatGPT, system, input) = (; input=vcat(NamedTuple[(role="developer", content=system)], input))
responsemodel(::Val, model) = model
responsemodel(::Union{Val{:openai},ChatGPT,Codex}, model) = subscriptionmodelid(model)

# Standard API rates per million tokens, not subscription charges.
# https://developers.openai.com/api/docs/pricing
const OPENAIPRICES = Dict(
    "gpt-5.6-luna" => (input=1//5, cached=1//50, output=6//5),
    "gpt-6-luna" => (input=1//10, cached=1//100, output=1//2),
    "gpt-6-sol" => (input=2//1, cached=1//5, output=10//1),
    "gpt-6-astra" => (input=10//1, cached=1//1, output=50//1),
    "gpt-6.1-terra" => (input=1//1, cached=1//20, output=5//1),
    "gpt-6.1-sol" => (input=2//1, cached=1//10, output=10//1),
    "gpt-6.2-sol" => (input=2//1, cached=1//10, output=10//1),
    "gpt-6.2-astra" => (input=8//1, cached=2//5, output=40//1),
)

cost(::Val, model, usage, written) = nothing
cost(::Union{Val{:openai_subscription},Codex}, model, usage, written) = openaicost(get(OPENAIPRICES, model, nothing), usage, written)
openaicost(::Nothing, usage, written) = nothing
function openaicost(prices, usage, written)
    rates = usage.input > 272_000 ? map(*, prices, (input=2, cached=2, output=3//2)) : prices
    # A 30-minute cache write is priced at 1.25× input. The base cost already counts it as input.
    cost(rates, usage) + written * (1//4) * rates.input / 1_000_000
end

# ChatGPT's direct Responses route can reuse a prefix when both routing hints
# stay the same across the conversation. Neither changes response storage.
cacheaffinity(::Val, request) = nothing
Base.@nospecializeinfer cacheaffinity(::ChatGPT, @nospecialize(request)) = getfield(request, :model).cache_affinity ? option(request, :conversation_id, nothing) : nothing
cacheoptions(::Nothing) = (;)
cacheoptions(id::UUID) = (; prompt_cache_key=string(id))
cacheheaders(::Nothing) = ()
cacheheaders(id::UUID) = ("session-id" => string(id),)

responsecallid(id) = first(split(string(id), '|'; limit=2))

Base.@nospecializeinfer function responsesinput(@nospecialize(request))
    model = getfield(request, :model)
    source = (model.protocol, model.endpoint, responsemodel(Val(model.protocol), model.model))
    history = getfield(request, :history)
    items = NamedTuple[]
    pending = Set{Symbol}()
    for index in 1:length(history)
        event = history[index]
        if event isa Union{FinalResponse,ToolRequests}
            native = event.native
            blocks = native isa NamedTuple && get(native, :source, nothing) == source ? native.blocks : synthesized(Val(:responses), event)
            append!(items, (get(block, :type, "") == "function_call" ? merge(block, (call_id=responsecallid(block.call_id),)) : block for block in blocks))
            foreach(call -> push!(pending, call.id), eventcalls(event))
        elseif event isa ToolsCompleted
            for result in event.results
                result.id in pending || continue
                delete!(pending, result.id)
                push!(items, (type="function_call_output", call_id=responsecallid(result.id), output=toolcontent(Val(:responses), result.value)))
            end
        elseif event isa UserMessage{AttachedMessage}
            push!(items, (role="user", content=assetparts(Val(:responses), event.content, Val(model.protocol))))
        else
            append!(items, wiremessages(Val(:responses), event, history))
        end
    end
    items
end

Base.@nospecializeinfer function requestbody(protocol::NativeResponses, @nospecialize(request))
    settings = getfield(request, :model)
    model = responsemodel(protocol, settings.model)
    fields = responseinstructions(protocol, getfield(request, :system), responsesinput(request))
    catalog = getfield(request, :tools)
    tools = isempty(catalog) ? (;) : (tools=map(tool -> merge((type="function", strict=false), toolschema(tool)), catalog),)
    (; model, fields..., tools..., cacheoptions(cacheaffinity(protocol, request))..., stream=true, store=false, include=("reasoning.encrypted_content",), responseoptions(protocol, settings.thinking)...)
end

# The Responses API pairs encrypted reasoning with its original output items.
# Replay full items (not item references) only when the provider and model match.
responseblock(::Union{ChatGPT,Val{:openai}}, item) = item
responseblock(protocol, item) = item.type == "reasoning" ? item : Base.structdiff(item, NamedTuple{(:id,)})

function responsesreply(model::Model, response)
    wire = responseevent(Val(:responses), response)
    id = responsemodel(Val(model.protocol), model.model)
    source = (model.protocol, model.endpoint, id)
    blocks = map(item -> responseblock(Val(model.protocol), item), response.output)
    reported = asobject(get(response, :usage, nothing))
    input_details = asobject(get(reported, :input_tokens_details, nothing))
    native = (; protocol=model.protocol === :chatgpt ? :openai_subscription : model.protocol,
        source, blocks, model_id=id, context_window=get(response, :context_window, nothing),
        cache_write=something(get(input_details, :cache_write_tokens, nothing), 0), usd=get(reported, :cost, nothing))
    modelreply(wire.content, eventcalls(wire), wire.usage, native)
end

const RESPONSE_TERMINALS = ("response.completed", "response.done", "response.incomplete")
const RESPONSE_RETRIES = ("server_error", "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable")
const RESPONSE_LIMITS = ("subscription_sharing_usage_limit_exceeded", "subscription_sharing_workplace_individual_usage_limit_exceeded")

# Provider messages can quote request contents. Keep only a machine error identifier.
responsecode(detail) = "unknown"
function responsecode(detail::NamedTuple)
    code = something(get(detail, :code, nothing), get(detail, :type, nothing), "unknown")
    code isa AbstractString && occursin(r"\A[a-z][a-z0-9_]{0,79}\z", code) ? String(code) : "unknown"
end

function responseerror(chunk)
    response = asobject(get(chunk, :response, chunk))
    responsecode(get(response, :error, get(chunk, :error, chunk)))
end

function responsefailure(error::HTTP.TimeoutError)
    seconds = round(error.timeout_ns / 1_000_000_000; digits=2)
    ChatGPTFailure("The model request timed out ($(error.operation), $(seconds)s). See [responses] in `jf --settings`.")
end

function responsetimeout(error, streamed)
    trace = RESPONSE_TRACE[]
    trace === nothing || trace(0, "transport_timeout")
    streamed ? responsefailure(error) : error
end

function responsesattempt(url, body, headers, emit, settings::ResponseSettings; post)
    streamed = false
    terminal = nothing
    code = nothing
    function receive(event)
        event.data in ("", "[DONE]") && return
        chunk = jsoninput(event.data)
        kind = get(chunk, :type, "")
        if kind in RESPONSE_TERMINALS
            terminal = chunk.response
        elseif kind in ("error", "response.failed")
            code = responseerror(chunk)
        elseif terminal === nothing && code === nothing
            for delta in responsedeltas(Val(Symbol(kind)), chunk)
                streamed = true
                emit(delta)
            end
        end
    end
    status = try
        post(url; headers, body, sse_callback=receive, cookies=false, retry=false, redirect=false, status_exception=false,
            connect_timeout=settings.connect_timeout_seconds, request_timeout=settings.request_timeout_seconds, read_idle_timeout=settings.read_idle_timeout_seconds).status
    catch error
        error isa InterruptException && rethrow()
        error isa HTTP.TimeoutError && terminal === nothing && code === nothing && return responsetimeout(error, streamed)
        # A mid-stream socket failure may occur after a complete response was read.
        terminal === nothing && code === nothing && !streamed && return :interrupted
        200
    end
    trace = RESPONSE_TRACE[]
    (code === nothing || trace === nothing) || trace(status, code)
    status == 401 && !streamed && return :unauthorized
    (status == 429 || code in RESPONSE_LIMITS) && return ChatGPTFailure("Model rate or subscription limit reached.")
    status == 403 && return ChatGPTFailure("This credential does not have access to the requested model.")
    status != 200 && return ChatGPTFailure("The model request failed (HTTP $status).")
    if code in RESPONSE_RETRIES || (code === nothing && terminal === nothing)
        return streamed ? ChatGPTFailure("The model stream was interrupted after the reply began. Retry the request.") : :interrupted
    end
    code === nothing || return ChatGPTFailure("The provider rejected the response ($code).")
    return terminal
end

Base.@nospecializeinfer function responsesstream(@nospecialize(request), emit, auth=getfield(request, :headers); post=HTTP.post)
    model = getfield(request, :model)
    isempty(model.model) && return ChatGPTFailure("Choose a model with /model ID or JULIAFOREVER_MODEL.")
    url = requesturl(model)
    affinity = cacheheaders(cacheaffinity(Val(model.protocol), request))
    headers = collect(("Content-Type" => "application/json", "Accept" => "text/event-stream", auth..., affinity...))
    # Never permit options to turn native streaming into a stored response.
    body = JSON.json(merge(requestbody(request), (stream=true, store=false)))
    settings = option(request, :responses, ResponseSettings())
    result = responsesattempt(url, body, headers, emit, settings; post)
    if result === :interrupted || result isa HTTP.TimeoutError
        result = responsesattempt(url, body, headers, emit, settings; post)
    end
    result isa HTTP.TimeoutError && return responsefailure(result)
    result === :interrupted && return ChatGPTFailure("The model stream ended without a completed reply after retrying.")
    result isa NamedTuple || return result
    get(result, :status, "completed") in ("completed", "incomplete") || return ChatGPTFailure("The model did not complete the response.")
    try
        responsesreply(model, result)
    catch error
        error isa InterruptException && rethrow()
        ChatGPTFailure("The model returned an invalid response or tool request.")
    end
end

function provider(::Union{Val{:openai},Val{:openrouter}}, request, emit)
    reply = responsesstream(request, emit)
    reply === :unauthorized ? ChatGPTFailure("The provider rejected its API key.") : reply
end
