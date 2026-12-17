const NativeResponses = Union{OpenAI,OpenRouter,ChatGPT,Codex}

@settings ResponseSettings responses(strict_tools, connect_timeout_seconds, read_idle_timeout_seconds, request_timeout_seconds)

responsesettings(values::NamedTuple) = ResponseSettings(; values...)
responsesettings(settings::ResponseSettings) = settings

supportsreasoning(model::Model) = model.protocol != :gemini && (Val(model.protocol) isa Union{Chat,Responses} || haskey(ACCOUNTS, model.protocol))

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
            for result in Iterators.filter(result -> result.id in pending, event.results)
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
    blocks = NamedTuple[responseblock(Val(model.protocol), item) for item in response.output]
    native = merge(wire.native, (; protocol=model.protocol === :chatgpt ? :openai_subscription : model.protocol,
        source=responsesource(model), blocks, model_id=model.model))
    modelreply(wire.content, eventcalls(wire), wire.usage, native)
end

const RESPONSE_TERMINALS = ("response.completed", "response.done", "response.incomplete")

@nospecializeinfer function responsesstream(@nospecialize(request), emit, auth=getfield(request, :headers); post=HTTP.post)
    model = getfield(request, :model)
    url = requesturl(model)
    affinity = cacheheaders(cacheaffinity(Val(model.protocol), request))
    headers = streamheaders(auth..., affinity...)
    body = JSON.json(merge(requestbody(request), (stream=true, store=false)))
    response = responseitems(url, headers, body, getfield(request, :responses), emit; post)
    responsesreply(model, response)
end

function responseitems(url, headers, body, settings, emit; post=HTTP.post)
    # Do not specialize the stream or the journal on provider-specific metadata and item IDs.
    completed = JSON.Object{String,Any}[]
    receive = receiver(emit, JSON.parse) do chunk
        kind = chunk.type
        (kind == "response.output_item.done" || kind in RESPONSE_TERMINALS) && push!(completed, chunk)
        responsedeltas(Val(Symbol(kind)), chunk)
    end
    post(url; headers, body, sse_callback=receive, cookies=false, retry=false, redirect=false,
        connect_timeout=settings.connect_timeout_seconds, request_timeout=settings.request_timeout_seconds, read_idle_timeout=settings.read_idle_timeout_seconds)
    streamresponse(Responses(), completed)
end

provider(::Union{OpenAI,OpenRouter}, request, emit) = responsesstream(request, emit)
