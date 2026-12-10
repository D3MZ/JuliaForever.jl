import HTTP, JSON

modelfailure(error::HTTP.StatusError) = RunFailure("The model request failed (HTTP $(error.status)).")

# Protocol references: https://developers.openai.com/api/reference/resources/chat
# https://developers.openai.com/api/reference/resources/responses
# https://platform.claude.com/docs/en/build-with-claude/streaming
# https://aistudio.google.com/api-reference/generate-content

Base.@kwdef struct Model
    protocol::Symbol = Symbol(DEFAULTS.model.protocol)
    model::String = DEFAULTS.model.model
    endpoint::String = defaultendpoint(Val(protocol))
    options::NamedTuple = (;)
    thinking::String = DEFAULTS.model.thinking
    cache_affinity::Bool = DEFAULTS.model.cache_affinity
end

Model(protocol, model, endpoint, options) = Model(; protocol, model, endpoint, options)
Model(protocol, model, endpoint, options, thinking) = Model(; protocol, model, endpoint, options, thinking)
modelvalues(model::Model) = (; model.protocol, model.model, model.endpoint, model.options, model.thinking, model.cache_affinity)

jsoninput(value::AbstractString) = symbolkeys(JSON.parse(value))
tooloutput(value::AbstractString) = value
tooloutput(value::TextPage) = value.text
tooloutput(value::ImagePage) = value.note
tooloutput(value) = JSON.json(value)
astext(::Nothing) = ""
astext(value::AbstractString) = value
astext(parts::Tuple) = join(get(part, :text, get(part, :refusal, "")) for part in parts)
asobject(::Nothing) = (;)
asobject(value) = value
asitems(::Nothing) = ()
asitems(value) = value

wiremessages(protocol, event::Event, history) = ()
wiremessages(protocol, event::UserMessage, history) = ((role="user", content=event.content),)
replydata(event::ActionResult) = (; call_id=event.id, response=replyvalue(event.value))
replydata(event::Failure) = (; error=eventtext(event))
wiremessages(protocol, event::Union{ActionResult,Failure}, history) = wiremessages(protocol, UserMessage(tooloutput(replydata(event))), history)
wiremessages(protocol, event::Union{FinalResponse,ToolRequests}, history) = assistantmessages(protocol, event, event.native)
assistantmessages(protocol, event, ::Nothing) = synthesized(protocol, event)
assistantmessages(protocol, event, native::NamedTuple) = nativeblocks(protocol, Val(native.protocol), native.blocks, event)
nativeblocks(::Val{P}, ::Val{P}, blocks, event) where P = blocks
nativeblocks(protocol, other, blocks, event) = synthesized(protocol, event)
historymessages(protocol, history) = Tuple(Iterators.flatten(wiremessages(protocol, event, history[begin:index]) for (index, event) in enumerate(history)))

chatcall(call) = (id=string(call.id), type="function", var"function"=(name=string(call.name), arguments=JSON.json(call.arguments)))
synthesized(::Val{:chat}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Val{:chat}, event::ToolRequests) = ((role="assistant", content=event.content, tool_calls=chatcall.(event.calls)),)
function wiremessages(protocol::Val{:chat}, event::ToolsCompleted, history)
    results = map(result -> (role="tool", tool_call_id=string(result.id), content=tooloutput(result.value)), event.results)
    images = toolimages(protocol, event)
    isempty(images) ? results : (results..., (role="user", content=images))
end

responsecall(call) = (type="function_call", call_id=string(call.id), name=string(call.name), arguments=JSON.json(call.arguments))
synthesized(::Val{:responses}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Val{:responses}, event::ToolRequests) = (((role="assistant", content=text) for text in (event.content,) if text ≠ "")..., responsecall.(event.calls)...)
wiremessages(protocol::Val{:responses}, event::ToolsCompleted, history) = map(result -> (type="function_call_output", call_id=string(result.id), output=toolcontent(protocol, result.value)), event.results)

claudecall(call) = (type="tool_use", id=string(call.id), name=string(call.name), input=call.arguments)
synthesized(::Val{:anthropic}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Val{:anthropic}, event::ToolRequests) = ((role="assistant", content=(((type="text", text=text) for text in (event.content,) if text ≠ "")..., claudecall.(event.calls)...)),)
wiremessages(protocol::Val{:anthropic}, event::ToolsCompleted, history) = ((role="user", content=map(result -> (type="tool_result", tool_use_id=string(result.id), content=toolcontent(protocol, result.value)), event.results)),)

geminiparts(content::AbstractString) = ((text=content,),)
geminiparts(content::Tuple) = content
wiremessages(::Val{:gemini}, event::UserMessage, history) = ((role="user", parts=geminiparts(event.content)),)

wiretext(::Val, text) = (; type="text", text)
wiretext(::Val{:responses}, text) = (; type="input_text", text)
wiretext(::Val{:gemini}, text) = (; text)

dataurl(mime, bytes) = "data:$mime;base64,$(base64encode(bytes))"
wireimage(::Val{:chat}, mime, bytes) = (type="image_url", image_url=(url=dataurl(mime, bytes),))
wireimage(::Val{:responses}, mime, bytes) = (type="input_image", image_url=dataurl(mime, bytes))
wireimage(::Val{:anthropic}, mime, bytes) = (type="image", source=(type="base64", media_type=mime, data=base64encode(bytes)))
wireimage(::Val{:gemini}, mime, bytes) = (inlineData=(mimeType=mime, data=base64encode(bytes)),)

pagebytes(asset::Asset) = assetbytes(ASSET_SOURCE[], asset)
pagebytes(bytes::Vector{UInt8}) = bytes
imageparts(protocol, note, mime, bytes) = (wiretext(protocol, note), wireimage(protocol, mime, bytes))
imageparts(protocol, note, mime, ::Nothing) = (wiretext(protocol, note * " Image data is no longer available."),)

toolcontent(protocol, value) = tooloutput(value)
toolcontent(protocol, value::ImagePage) = imageparts(protocol, value.note, value.mime, pagebytes(value.data))
function toolcontent(protocol, value::ShellImage)
    text = value.output.text
    image = toolcontent(protocol, value.image)
    isempty(text) ? image : (wiretext(protocol, text), image...)
end
outputimages(value) = ()
outputimages(value::ImagePage) = (value,)
outputimages(value::ShellImage) = (value.image,)
toolimages(protocol, event) = Tuple(Iterators.flatten(toolcontent(protocol, image) for result in event.results for image in outputimages(result.value)))

function wireasset(protocol, asset)
    bytes = assetbytes(ASSET_SOURCE[], asset)
    label = "Attachment: $(asset.name) ($(asset.mime), ID $(asset.id))"
    if bytes === nothing
        (wiretext(protocol, label),)
    elseif isimage(asset)
        (wiretext(protocol, label), wireimage(protocol, asset.mime, bytes))
    elseif asset.mime == "text/plain"
        (wiretext(protocol, label * "\n" * String(bytes)),)
    else
        (wiretext(protocol, label),)
    end
end

function wireasset(protocol::Val{:responses}, asset, ::Val{:openai})
    bytes = asset.mime == "application/pdf" ? assetbytes(ASSET_SOURCE[], asset) : nothing
    bytes === nothing ? wireasset(protocol, asset) : ((type="input_file", filename=asset.name, file_data=dataurl(asset.mime, bytes)),)
end
wireasset(protocol, asset, route) = wireasset(protocol, asset)

function assetparts(protocol, message, route=protocol)
    parts = isempty(message.text) ? () : (wiretext(protocol, message.text),)
    (parts..., Iterators.flatten(wireasset(protocol, asset, route) for asset in message.files)...)
end

wiremessages(protocol, event::UserMessage{AttachedMessage}, history) = ((role="user", content=assetparts(protocol, event.content)),)
wiremessages(protocol::Val{:gemini}, event::UserMessage{AttachedMessage}, history) = ((role="user", parts=assetparts(protocol, event.content)),)
synthesized(::Val{:gemini}, event::FinalResponse) = ((role="model", parts=((text=event.content,),)),)
# Imported tool history has no native signature: https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/thinking/thought-signatures
geminicall(call) = (functionCall=(id=string(call.id), name=string(call.name), args=call.arguments), thoughtSignature="skip_thought_signature_validator")
synthesized(::Val{:gemini}, event::ToolRequests) = ((role="model", parts=(((text=text,) for text in (event.content,) if text ≠ "")..., geminicall.(event.calls)...)),)
eventcalls(::Event) = ()
eventcalls(event::ToolRequests) = event.calls
callname(history, id) = last(Tuple(call.name for event in history for call in eventcalls(event) if call.id == id))
geminiresult(value) = value
geminiresult(value::Union{TextPage,ImagePage,ShellOutput,ShellImage}) = tooloutput(value)

function wiremessages(protocol::Val{:gemini}, event::ToolsCompleted, history)
    parts = map(result -> (functionResponse=(id=string(result.id), name=string(callname(history, result.id)), response=(result=geminiresult(result.value),)),), event.results)
    results = (role="user", parts=parts)
    images = toolimages(protocol, event)
    isempty(images) ? (results,) : (results, (role="user", parts=images))
end

toolschema(tool) = (name=string(tool.name), description=tool.description, parameters=tool.parameters)
Base.@nospecializeinfer function requestbody(@nospecialize(request))
    model = getfield(request, :model)
    merge(requestbody(Val(model.protocol), request), model.options, option(request, :options, (;)))
end
requestbody(protocol::Val{:chat}, request) = (; model=request.model.model, messages=((role="system", content=request.system), historymessages(protocol, request.history)...), tools=map(tool -> (type="function", var"function"=toolschema(tool)), request.tools), stream=true, stream_options=(include_usage=true,), responseoptions(protocol, request.model.thinking)...)
requestbody(protocol::Val{:responses}, request) = (; model=request.model.model, instructions=request.system, input=historymessages(protocol, request.history), tools=map(tool -> merge((type="function",), toolschema(tool)), request.tools), stream=true, store=false, include=("reasoning.encrypted_content",), responseoptions(protocol, request.model.thinking)...)
requestbody(protocol::Val{:anthropic}, request) = (; model=request.model.model, system=request.system, messages=historymessages(protocol, request.history), tools=map(tool -> (name=string(tool.name), description=tool.description, input_schema=tool.parameters), request.tools), max_tokens=providersettings(protocol).max_tokens, stream=true, responseoptions(protocol, request.model.thinking)...)
requestbody(protocol::Val{:gemini}, request) = (systemInstruction=(parts=((text=request.system,),),), contents=historymessages(protocol, request.history), tools=((functionDeclarations=toolschema.(request.tools),),))

requesturl(model::Model) = requesturl(Val(model.protocol), model)
endpointpath(model, path) = rstrip(model.endpoint, '/') * path
requesturl(::Val{:chat}, model) = endpointpath(model, "/chat/completions")
requesturl(::Union{Val{:responses},Val{:openai},Val{:openrouter}}, model) = endpointpath(model, "/responses")
requesturl(::Val{:anthropic}, model) = endpointpath(model, "/messages")
requesturl(::Val{:gemini}, model) = endpointpath(model, "/models/$(model.model):streamGenerateContent?alt=sse")

usagevalues(input, output, cached=0, reasoning=0) = (; input, output, cached, reasoning)
normalizedusage(::Val{:chat}, usage) = usagevalues(get(usage, :prompt_tokens, 0), get(usage, :completion_tokens, 0), get(asobject(get(usage, :prompt_tokens_details, (;))), :cached_tokens, 0), get(asobject(get(usage, :completion_tokens_details, (;))), :reasoning_tokens, 0))
normalizedusage(::Val{:responses}, usage) = usagevalues(get(usage, :input_tokens, 0), get(usage, :output_tokens, 0), get(asobject(get(usage, :input_tokens_details, nothing)), :cached_tokens, 0), get(asobject(get(usage, :output_tokens_details, nothing)), :reasoning_tokens, 0))
normalizedusage(::Val{:anthropic}, usage) = usagevalues(get(usage, :input_tokens, 0) + get(usage, :cache_read_input_tokens, 0) + get(usage, :cache_creation_input_tokens, 0), get(usage, :output_tokens, 0), get(usage, :cache_read_input_tokens, 0), get(asobject(get(usage, :output_tokens_details, (;))), :thinking_tokens, 0))
normalizedusage(::Val{:gemini}, usage) = usagevalues(get(usage, :promptTokenCount, 0) + get(usage, :toolUsePromptTokenCount, 0), get(usage, :candidatesTokenCount, 0) + get(usage, :thoughtsTokenCount, 0), get(usage, :cachedContentTokenCount, 0), get(usage, :thoughtsTokenCount, 0))

function billing(response, input_details)
    reported = asobject(get(response, :usage, nothing))
    details = asobject(get(reported, input_details, nothing))
    (; resolved_model=get(response, :model, nothing), usd=get(reported, :cost, nothing),
        cache_write=something(get(details, :cache_write_tokens, nothing), 0), context_window=get(response, :context_window, nothing))
end

function responseevent(protocol::Val{:chat}, response)
    message = first(response.choices).message
    calls = Tuple(ToolCall(Symbol(call.id), Symbol(call.var"function".name), jsoninput(call.var"function".arguments)) for call in asitems(get(message, :tool_calls, ())))
    modelreply(astext(get(message, :content, "")) * astext(get(message, :refusal, "")), calls, normalizedusage(protocol, asobject(get(response, :usage, (;)))), (; protocol=:chat, blocks=(message,), billing(response, :prompt_tokens_details)...))
end

function responseevent(protocol::Val{:responses}, response)
    calls = Tuple(ToolCall(Symbol(block.call_id), Symbol(block.name), jsoninput(block.arguments)) for block in response.output if block.type == "function_call")
    content = join(get(part, :text, get(part, :refusal, "")) for block in response.output for part in get(block, :content, ()) if get(part, :type, "") ∈ ("output_text", "refusal"))
    modelreply(content, calls, normalizedusage(protocol, asobject(get(response, :usage, nothing))), (; protocol=:responses, blocks=response.output, billing(response, :input_tokens_details)...))
end

function responseevent(protocol::Val{:anthropic}, response)
    calls = Tuple(ToolCall(Symbol(block.id), Symbol(block.name), block.input) for block in response.content if block.type == "tool_use")
    content = join(block.text for block in response.content if block.type == "text")
    usage = get(response, :usage, (;))
    native = (protocol=:anthropic, blocks=((role="assistant", content=response.content),), cache_write=get(usage, :cache_creation_input_tokens, 0))
    modelreply(content, calls, normalizedusage(protocol, usage), native)
end

function responseevent(protocol::Val{:gemini}, response)
    content = first(response.candidates).content
    calls = Tuple(ToolCall(Symbol(get(() -> "call_$(uuid4())", part.functionCall, :id)), Symbol(part.functionCall.name), get(part.functionCall, :args, (;))) for part in content.parts if haskey(part, :functionCall))
    text = join(get(part, :text, "") for part in content.parts if !get(part, :thought, false))
    modelreply(text, calls, normalizedusage(protocol, get(response, :usageMetadata, (;))), (protocol=:gemini, blocks=(content,)))
end

function streamdeltas(::Val{:chat}, chunk)
    choices = filter(choice -> choice.index == 0, get(chunk, :choices, ()))
    text = Tuple(StreamDelta(kind, text) for choice in choices for (key, kind) in ((:content, :text), (:refusal, :text), (:reasoning_content, :reasoning)) for text in (astext(get(choice.delta, key, "")),) if text ≠ "")
    arguments = Tuple(StreamDelta(:arguments, text) for choice in choices for call in asitems(get(choice.delta, :tool_calls, ())) for text in (get(get(call, :function, (;)), :arguments, ""),) if text ≠ "")
    (text..., arguments...)
end
streamdeltas(::Val{:responses}, chunk) = responsedeltas(Val(Symbol(chunk.type)), chunk)
responsedeltas(kind, chunk) = ()
responsedeltas(::Val{Symbol("response.output_text.delta")}, chunk) = (StreamDelta(:text, chunk.delta),)
responsedeltas(::Val{Symbol("response.refusal.delta")}, chunk) = (StreamDelta(:text, chunk.delta),)
responsedeltas(::Val{Symbol("response.reasoning_summary_text.delta")}, chunk) = (StreamDelta(:reasoning, chunk.delta),)
responsedeltas(::Val{Symbol("response.function_call_arguments.delta")}, chunk) = (StreamDelta(:arguments, chunk.delta),)
streamdeltas(::Val{:anthropic}, chunk) = claudedeltas(Val(Symbol(get(chunk, :type, ""))), chunk)
claudedeltas(kind, chunk) = ()
claudedeltas(::Val{:content_block_delta}, chunk) = Tuple(StreamDelta(kind, text) for (key, kind) in ((:text, :text), (:thinking, :reasoning), (:partial_json, :arguments)) for text in (get(chunk.delta, key, ""),) if text ≠ "")
streamdeltas(::Val{:gemini}, chunk) = Tuple(StreamDelta(ifelse(get(part, :thought, false), :reasoning, :text), part.text) for candidate in get(chunk, :candidates, ()) if get(candidate, :index, 0) == 0 for part in get(get(candidate, :content, (;)), :parts, ()) if haskey(part, :text))

fragmentfield(key, values) = last(values)
fragmentfield(::Union{Val{:content},Val{:reasoning_content},Val{:refusal},Val{:arguments},Val{:name},Val{:id}}, values) = join(astext.(values))
fragmentfield(::Val{:function}, values) = mergefragments(values)
fragmentfield(::Val{:tool_calls}, values) = mergecalls(Tuple(Iterators.flatten(asitems.(values))))
mergefragments(values) = (; (key => fragmentfield(Val(key), Tuple(value[key] for value in values if haskey(value, key))) for key in unique(collect(Iterators.flatten(keys.(values)))))...)
mergecalls(values) = Tuple((; (key => value for (key, value) in pairs(mergefragments(filter(call -> call.index == index, values))) if key ≠ :index)...) for index in sort(unique([call.index for call in values])))

function streamresponse(::Val{:chat}, chunks)
    deltas = Tuple(choice.delta for chunk in chunks for choice in get(chunk, :choices, ()) if choice.index == 0)
    usage = merge((;), (asobject(get(chunk, :usage, (;))) for chunk in chunks)...)
    model = isempty(chunks) ? nothing : get(first(chunks), :model, nothing)
    (choices=((message=merge((role="assistant", content=""), mergefragments(deltas)),),), usage=usage, model)
end

streamresponse(::Val{:responses}, chunks) = last(chunk.response for chunk in chunks if chunk.type ∈ ("response.completed", "response.incomplete"))
claudefragments(chunks, index) = Tuple(chunk.delta for chunk in chunks if get(chunk, :type, "") == "content_block_delta" && chunk.index == index)
claudeblock(start, deltas) = claudeblock(Val(Symbol(start.type)), start, deltas)
claudeblock(kind, start, deltas) = start
function claudeblock(::Val{:text}, start, deltas)
    text = get(start, :text, "") * join(get(delta, :text, "") for delta in deltas)
    citations = (get(start, :citations, ())..., (delta.citation for delta in deltas if haskey(delta, :citation))...)
    merge(start, (; text), (; (key => value for (key, value) in pairs((; citations)) if value ≠ ())...))
end
claudeblock(::Val{:thinking}, start, deltas) = merge(start, (thinking=get(start, :thinking, "") * join(get(delta, :thinking, "") for delta in deltas), signature=get(start, :signature, "") * join(get(delta, :signature, "") for delta in deltas)))
toolinput(initial, ::Tuple{}) = initial
toolinput(initial, fragments::Tuple) = jsoninput(join(fragments))
claudeblock(::Val{:tool_use}, start, deltas) = merge(start, (input=toolinput(start.input, Tuple(delta.partial_json for delta in deltas if haskey(delta, :partial_json) && delta.partial_json ≠ "")),))

function streamresponse(::Val{:anthropic}, chunks)
    content = Tuple(claudeblock(chunk.content_block, claudefragments(chunks, chunk.index)) for chunk in chunks if chunk.type == "content_block_start")
    usage = merge((;), (get(get(chunk, :message, chunk), :usage, (;)) for chunk in chunks)...)
    (; content, usage)
end

function streamresponse(::Val{:gemini}, chunks)
    parts = Tuple(part for chunk in chunks for candidate in get(chunk, :candidates, ()) if get(candidate, :index, 0) == 0 for part in get(get(candidate, :content, (;)), :parts, ()))
    usageMetadata = merge((;), (get(chunk, :usageMetadata, (;)) for chunk in chunks)...)
    (candidates=((content=(role="model", parts=parts),),), usageMetadata=usageMetadata)
end

Base.@nospecializeinfer provider(@nospecialize(request), emit) = provider(Val(request.model.protocol), request, emit)

function provider(protocol, request, emit)
    chunks = Any[]
    function receive(event)
        for data in filter(data -> data ∉ ("", "[DONE]"), (event.data,))
            chunk = jsoninput(data)
            push!(chunks, chunk)
            foreach(emit, streamdeltas(protocol, chunk))
        end
    end
    HTTP.post(requesturl(request.model); headers=collect(("Content-Type" => "application/json", "Accept" => "text/event-stream", request.headers...)), body=JSON.json(requestbody(request)), sse_callback=receive, retry=false)
    responseevent(protocol, streamresponse(protocol, chunks))
end

builtin!(:provider, _ -> provider; name="Model provider", description="Encode requests and stream model responses.", category="Core")
