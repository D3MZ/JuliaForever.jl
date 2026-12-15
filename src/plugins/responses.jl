const NativeResponses = Union{OpenAI,OpenRouter,ChatGPT,Codex}

@kwdef struct ResponseSettings
    strict_tools::Bool = DEFAULTS.responses.strict_tools
    connect_timeout_seconds::Int = DEFAULTS.responses.connect_timeout_seconds
    read_idle_timeout_seconds::Int = DEFAULTS.responses.read_idle_timeout_seconds
    request_timeout_seconds::Int = DEFAULTS.responses.request_timeout_seconds
end

responsesettings(values::NamedTuple) = responsesettings(ResponseSettings(; values...))
function responsesettings(settings::ResponseSettings)
    min(settings.connect_timeout_seconds, settings.read_idle_timeout_seconds, settings.request_timeout_seconds) >= 0 || throw(ArgumentError("Responses timeouts must be nonnegative seconds (zero disables the timeout)."))
    settings
end

supportsreasoning(model::Model) = Val(model.protocol) isa Union{NativeResponses,Responses,Chat,Anthropic}

subscription(::Val) = false
subscription(::Union{ChatGPT,Codex}) = true
subscription(model::Model) = subscription(Val(model.protocol))

responseoptions(protocol, effort) = isempty(effort) ? (;) : effortfields(protocol, effort)
effortfields(::Union{NativeResponses,Responses}, effort) = (reasoning=(; effort),)
effortfields(::Union{ChatGPT,Codex}, effort) = (reasoning=(; effort, summary="auto"),)
effortfields(::Chat, effort) = (; reasoning_effort=effort)
effortfields(::Anthropic, effort) = (output_config=(; effort),)
responseinstructions!(::Val, system, input) = (; instructions=system, input)
responseinstructions!(::ChatGPT, system, input) = (; input=pushfirst!(input, (role="developer", content=system)))

responsesource(model) = (model.protocol, model.endpoint, model.model)

cacheaffinity(::Val, request) = ()
@nospecializeinfer cacheaffinity(::ChatGPT, @nospecialize(request)) = getfield(request, :model).cache_affinity ? getfield(request, :conversation_id) : ()
cacheoptions(::Union{Nothing,Tuple{}}) = (;)
cacheoptions(id::UUID) = (; prompt_cache_key=string(id))
cacheheaders(::Union{Nothing,Tuple{}}) = ()
cacheheaders(id::UUID) = ("session-id" => string(id),)

responsecallid(id) = first(eachsplit(string(id), '|'; limit=2))

@nospecializeinfer function responsesinput(@nospecialize(request))
    model = getfield(request, :model)
    source = responsesource(model)
    history = getfield(request, :history)
    items = NamedTuple[]
    pending = Set{Symbol}()
    for index in 1:length(history)
        event = history[index]
        if event isa Union{FinalResponse,ToolRequests}
            native = event.native
            blocks = native isa NamedTuple && get(native, :source, nothing) == source ? native.blocks : synthesized(Responses(), event)
            append!(items, (get(block, :type, "") == "function_call" ? merge(block, (call_id=responsecallid(block.call_id),)) : block for block in blocks))
            foreach(call -> push!(pending, call.id), eventcalls(event))
        elseif event isa ToolsCompleted
            for result in event.results
                result.id in pending || continue
                delete!(pending, result.id)
                push!(items, (type="function_call_output", call_id=responsecallid(result.id), output=toolcontent(Responses(), result.value)))
            end
        elseif event isa UserMessage{AttachedMessage}
            push!(items, (role="user", content=assetparts(Responses(), event.content, Val(model.protocol))))
        else
            append!(items, wiremessages(Responses(), event, history))
        end
    end
    items
end

stricttools(::Val, settings) = Val(false)
stricttools(::Union{ChatGPT,OpenAI}, settings) = Val(settings.strict_tools)

constrain(schema) = schema
constrain(schema::NamedTuple{(:anyOf,)}) = (; anyOf=map(constrain, schema.anyOf))
constrain(schema::NamedTuple{(:type,:items)}) = merge(schema, (; items=constrain(schema.items)))
constrain(schema::NamedTuple{(:type,:properties,:required,:additionalProperties)}) =
    merge(schema, (; properties=map(constrain, schema.properties), required=map(string, keys(schema.properties))))

responsetool(tool, ::Val{false}) = merge((type="function", strict=false), toolschema(tool))
function responsetool(tool, ::Val{true})
    schema = toolschema(tool)
    merge((type="function", strict=true), schema, (; parameters=constrain(schema.parameters)))
end

@nospecializeinfer function requestbody(protocol::NativeResponses, @nospecialize(request))
    settings = getfield(request, :model)
    model = settings.model
    fields = responseinstructions!(protocol, getfield(request, :system), responsesinput(request))
    catalog = getfield(request, :tools)
    strict = stricttools(protocol, getfield(request, :responses))
    tools = isempty(catalog) ? (;) : (tools=map(Base.Fix2(responsetool, strict), catalog),)
    (; model, fields..., tools..., cacheoptions(cacheaffinity(protocol, request))..., stream=true, store=false, include=("reasoning.encrypted_content",), responseoptions(protocol, settings.thinking)...)
end

responseblock(::Union{ChatGPT,OpenAI}, item) = item
responseblock(protocol, item) = item.type == "reasoning" ? item : Base.structdiff(item, NamedTuple{(:id,)})

function responsesreply(model::Model, response)
    wire = responseevent(Responses(), response)
    blocks = map(item -> responseblock(Val(model.protocol), item), response.output)
    native = merge(wire.native, (; protocol=model.protocol === :chatgpt ? :openai_subscription : model.protocol,
        source=responsesource(model), blocks, model_id=model.model))
    modelreply(wire.content, eventcalls(wire), wire.usage, native)
end

const RESPONSE_TERMINALS = ("response.completed", "response.done", "response.incomplete")
const RESPONSE_RETRIES = ("server_error", "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable")
const RESPONSE_LIMITS = ("subscription_sharing_usage_limit_exceeded", "subscription_sharing_workplace_individual_usage_limit_exceeded")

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

visibledelta(delta) = delta.kind === :text && !isempty(delta.text)

responsecompletion(state, response::NamedTuple) = (merge(state, (; terminal=response)), ())
responsecompletion(state, response) = (merge(state, (; code="invalid_response")), ())

function responseprogress(state, chunk)
    kind = get(chunk, :type, "")
    if kind in RESPONSE_TERMINALS
        responsecompletion(state, get(chunk, :response, nothing))
    elseif kind in ("error", "response.failed")
        (merge(state, (; code=responseerror(chunk))), ())
    else
        deltas = isempty(state.terminal) && isempty(state.code) ? responsedeltas(Val(Symbol(kind)), chunk) : ()
        # Reasoning and arguments can be retried before visible text; tools only run after completion.
        (state.visible || !any(visibledelta, deltas) ? state : merge(state, (; visible=true)), deltas)
    end
end

function responseoutcome(status::Integer, state)
    (; visible, terminal, code) = state
    if status == 401 && !visible
        :unauthorized
    elseif status == 429 || code in RESPONSE_LIMITS
        ChatGPTFailure("Model rate or subscription limit reached.")
    elseif status == 403
        ChatGPTFailure("This credential does not have access to the requested model.")
    elseif status != 200
        ChatGPTFailure("The model request failed (HTTP $status).")
    elseif code in RESPONSE_RETRIES || (isempty(code) && isempty(terminal))
        visible ? ChatGPTFailure("The model stream was interrupted after the reply began. Retry the request.") : :interrupted
    elseif !isempty(code)
        ChatGPTFailure("The provider rejected the response ($code).")
    else
        terminal
    end
end
responseoutcome(status, state) = status
responseinterruption(error::InterruptException, state) = throw(error)
responseinterruption(error::HTTP.TimeoutError, state) = isempty(state.terminal) && isempty(state.code) ? responsetimeout(error, state.visible) : 200
responseinterruption(error, state) = isempty(state.terminal) && isempty(state.code) && !state.visible ? :interrupted : 200

function responsesattempt(url, body, headers, emit, settings::ResponseSettings=ResponseSettings(); post)
    state = (; visible=false, terminal=(;), code="")
    function receive(event)
        if !(event.data in ("", "[DONE]"))
            state, deltas = responseprogress(state, jsoninput(event.data))
            foreach(emit, deltas)
        end
        state
    end
    status = try
        post(url; headers, body, sse_callback=receive, cookies=false, retry=false, redirect=false, status_exception=false,
            connect_timeout=settings.connect_timeout_seconds, request_timeout=settings.request_timeout_seconds, read_idle_timeout=settings.read_idle_timeout_seconds).status
    catch error
        responseinterruption(error, state)
    end
    trace = RESPONSE_TRACE[]
    isempty(state.code) || trace === nothing || !(status isa Integer) || trace(status, state.code)
    responseoutcome(status, state)
end

@nospecializeinfer function responsesstream(@nospecialize(request), emit, auth=getfield(request, :headers); post=HTTP.post)
    model = getfield(request, :model)
    isempty(model.model) ? ChatGPTFailure("Choose a model with /model ID or JULIAFOREVER_MODEL.") : streamresponses(request, model, emit, auth; post)
end

@nospecializeinfer function streamresponses(@nospecialize(request), model::Model, emit, auth; post)
    url = requesturl(model)
    affinity = cacheheaders(cacheaffinity(Val(model.protocol), request))
    headers = streamheaders(auth..., affinity...)
    body = JSON.json(merge(requestbody(request), (stream=true, store=false)))
    settings = getfield(request, :responses)
    result = responsesattempt(url, body, headers, emit, settings; post)
    if result === :interrupted || result isa HTTP.TimeoutError
        result = responsesattempt(url, body, headers, emit, settings; post)
    end
    responsesresult(model, result)
end

responsesresult(model, result) = result
responsesresult(model, result::Symbol) = result === :interrupted ? ChatGPTFailure("The model stream ended without a completed reply after retrying.") : result
function responsesresult(model, result::NamedTuple)
    if get(result, :status, "completed") in ("completed", "incomplete")
        try
            responsesreply(model, result)
        catch error
            error isa InterruptException && rethrow()
            ChatGPTFailure("The model returned an invalid response or tool request.")
        end
    else
        ChatGPTFailure("The model did not complete the response.")
    end
end

responsesresult(model, error::HTTP.TimeoutError) = responsefailure(error)

function provider(::Union{OpenAI,OpenRouter}, request, emit)
    reply = responsesstream(request, emit)
    reply === :unauthorized ? ChatGPTFailure("The provider rejected its API key.") : reply
end
