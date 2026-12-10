# These routes share a wire format, not credentials or opaque reasoning state.
const NativeResponses = Union{Val{:openai},Val{:openrouter},ChatGPT,Codex}

Base.@kwdef struct ResponseSettings
    connect_timeout_seconds::Int = DEFAULTS.responses.connect_timeout_seconds
    read_idle_timeout_seconds::Int = DEFAULTS.responses.read_idle_timeout_seconds
    request_timeout_seconds::Int = DEFAULTS.responses.request_timeout_seconds
end

responseconfig(values::NamedTuple) = responseconfig(ResponseSettings(; values...))
function responseconfig(settings::ResponseSettings)
    min(settings.connect_timeout_seconds, settings.read_idle_timeout_seconds, settings.request_timeout_seconds) >= 0 || throw(ArgumentError("Responses timeouts must be nonnegative seconds (zero disables the timeout)."))
    settings
end

supportsreasoning(model::Model) = Val(model.protocol) isa Union{NativeResponses,Val{:responses},Val{:chat},Val{:anthropic}}

subscription(::Val) = false
subscription(::Union{ChatGPT,Codex}) = true
subscription(model::Model) = subscription(Val(model.protocol))

responseoptions(protocol, effort) = isempty(effort) ? (;) : effortfields(protocol, effort)
effortfields(::Val, effort) = (reasoning=(; effort),)
effortfields(::Union{ChatGPT,Codex}, effort) = (reasoning=(; effort, summary="auto"),)
effortfields(::Val{:chat}, effort) = (; reasoning_effort=effort)
effortfields(::Val{:anthropic}, effort) = (output_config=(; effort),)
responseinstructions(::Val, system, input) = (; instructions=system, input)
responseinstructions(::ChatGPT, system, input) = (; input=pushfirst!(input, (role="developer", content=system)))

responsesource(model) = (model.protocol, model.endpoint, model.model)

# ChatGPT's direct Responses route can reuse a prefix when both routing hints
# stay the same across the conversation. Neither changes response storage.
cacheaffinity(::Val, request) = nothing
Base.@nospecializeinfer cacheaffinity(::ChatGPT, @nospecialize(request)) = getfield(request, :model).cache_affinity ? option(request, :conversation_id, nothing) : nothing
cacheoptions(::Nothing) = (;)
cacheoptions(id::UUID) = (; prompt_cache_key=string(id))
cacheheaders(::Nothing) = ()
cacheheaders(id::UUID) = ("session-id" => string(id),)

responsecallid(id) = first(eachsplit(string(id), '|'; limit=2))

Base.@nospecializeinfer function responsesinput(@nospecialize(request))
    model = getfield(request, :model)
    source = responsesource(model)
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
    model = settings.model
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
    blocks = map(item -> responseblock(Val(model.protocol), item), response.output)
    native = merge(wire.native, (; protocol=model.protocol === :chatgpt ? :openai_subscription : model.protocol,
        source=responsesource(model), blocks, model_id=model.model))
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

function responsetimeout(error, visible)
    trace = RESPONSE_TRACE[]
    trace === nothing || trace(0, "transport_timeout")
    visible ? responsefailure(error) : error
end

function responsesattempt(url, body, headers, emit, settings::ResponseSettings; post)
    visible = false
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
                # The run only executes tools from a completed response. Unfinished reasoning and arguments can be retried without replaying a visible reply or tool action.
                visible |= delta.kind === :text && !isempty(delta.text)
                emit(delta)
            end
        end
    end
    status = try
        post(url; headers, body, sse_callback=receive, cookies=false, retry=false, redirect=false, status_exception=false,
            connect_timeout=settings.connect_timeout_seconds, request_timeout=settings.request_timeout_seconds, read_idle_timeout=settings.read_idle_timeout_seconds).status
    catch error
        error isa InterruptException && rethrow()
        error isa HTTP.TimeoutError && terminal === nothing && code === nothing && return responsetimeout(error, visible)
        # A mid-stream socket failure may occur after a complete response was read.
        terminal === nothing && code === nothing && !visible && return :interrupted
        200
    end
    trace = RESPONSE_TRACE[]
    (code === nothing || trace === nothing) || trace(status, code)
    status == 401 && !visible && return :unauthorized
    (status == 429 || code in RESPONSE_LIMITS) && return ChatGPTFailure("Model rate or subscription limit reached.")
    status == 403 && return ChatGPTFailure("This credential does not have access to the requested model.")
    status != 200 && return ChatGPTFailure("The model request failed (HTTP $status).")
    if code in RESPONSE_RETRIES || (code === nothing && terminal === nothing)
        return visible ? ChatGPTFailure("The model stream was interrupted after the reply began. Retry the request.") : :interrupted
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
