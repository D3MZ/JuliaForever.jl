import HTTP, JSON

const Chat = Val{:chat}
const Responses = Val{:responses}
const Anthropic = Val{:anthropic}
const Gemini = Val{:gemini}
const OpenAI = Val{:openai}
const OpenRouter = Val{:openrouter}



@kwdef struct Model
    protocol::Symbol = Symbol(DEFAULTS.model.protocol)
    model::String = DEFAULTS.model.model
    endpoint::String = defaultendpoint(Val(protocol))
    options::NamedTuple = (;)
    thinking::String = DEFAULTS.model.thinking
    cache_affinity::Bool = DEFAULTS.model.cache_affinity
end

Model(protocol, model, endpoint, options, thinking=DEFAULTS.model.thinking) = Model(; protocol, model, endpoint, options, thinking)
Model(model::Model) = model
Model(values::NamedTuple) = Model(; values..., protocol=Symbol(get(values, :protocol, DEFAULTS.model.protocol)))

jsoninput(value::AbstractString) = symbolkeys(JSON.parse(value))
tooloutput(value::AbstractString) = value
tooloutput(value::TextPage) = value.text
tooloutput(value::ImagePage) = value.note
assetresult(asset) = (; asset=string(asset.id), asset.name, asset.mime)
tooloutput(asset::Asset) = JSON.json(assetresult(asset))
@nospecializeinfer tooloutput(@nospecialize(value::Output)) = tooloutput(getfield(value, :preview))
tooloutput(value::Object{T}) where T = JSON.json((; ref=string(value), type=string(nameof(T)), bytes=value.bytes))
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
replydata(event::ActionResult{<:RunResult}) = (; call_id=event.id, run=event.value.run, status=event.value.status, response=replyvalue(event.value))
replydata(event::Failure) = (; error=eventtext(event))
wiremessages(protocol, event::Union{ActionResult,Failure}, history) = wiremessages(protocol, UserMessage(tooloutput(replydata(event))), history)
wiremessages(protocol, event::Union{FinalResponse,ToolRequests}, history) = assistantmessages(protocol, event, event.native)
assistantmessages(protocol, event, ::Nothing) = synthesized(protocol, event)
assistantmessages(protocol, event, native::NamedTuple) = nativeblocks(protocol, Val(native.protocol), native.blocks, event)
nativeblocks(::Val{P}, ::Val{P}, blocks, event) where P = blocks
nativeblocks(protocol, other, blocks, event) = synthesized(protocol, event)
historymessages(protocol, history) = Tuple(Iterators.flatten(wiremessages(protocol, event, Iterators.take(history, index)) for (index, event) in enumerate(history)))

chatcall(call) = (id=string(call.id), type="function", var"function"=(name=string(call.name), arguments=JSON.json(call.arguments)))
synthesized(::Union{Chat,Responses,Anthropic}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Chat, event::ToolRequests) = ((role="assistant", content=event.content, tool_calls=chatcall.(event.calls)),)
function wiremessages(protocol::Chat, event::ToolsCompleted, history)
    results = map(result -> (role="tool", tool_call_id=string(result.id), content=tooloutput(result.value)), event.results)
    images = toolimages(protocol, event)
    isempty(images) ? results : (results..., (role="user", content=images))
end

responsecall(call) = (type="function_call", call_id=string(call.id), name=string(call.name), arguments=JSON.json(call.arguments))
synthesized(::Responses, event::ToolRequests) = (((role="assistant", content=text) for text in (event.content,) if text ≠ "")..., responsecall.(event.calls)...)
wiremessages(protocol::Responses, event::ToolsCompleted, history) = map(result -> (type="function_call_output", call_id=string(result.id), output=toolcontent(protocol, result.value)), event.results)

claudecall(call) = (type="tool_use", id=string(call.id), name=string(call.name), input=call.arguments)
synthesized(::Anthropic, event::ToolRequests) = ((role="assistant", content=(((type="text", text=text) for text in (event.content,) if text ≠ "")..., claudecall.(event.calls)...)),)
wiremessages(protocol::Anthropic, event::ToolsCompleted, history) = ((role="user", content=map(result -> (type="tool_result", tool_use_id=string(result.id), content=toolcontent(protocol, result.value)), event.results)),)

geminiparts(content::AbstractString) = ((text=content,),)
geminiparts(content::Tuple) = content
wiremessages(::Gemini, event::UserMessage, history) = ((role="user", parts=geminiparts(event.content)),)

wiretext(::Val, text) = (; type="text", text)
wiretext(::Responses, text) = (; type="input_text", text)
wiretext(::Gemini, text) = (; text)

dataurl(mime, bytes) = "data:$mime;base64,$(base64encode(bytes))"
wireimage(::Chat, mime, bytes) = (type="image_url", image_url=(url=dataurl(mime, bytes),))
wireimage(::Responses, mime, bytes) = (type="input_image", image_url=dataurl(mime, bytes))
wireimage(::Anthropic, mime, bytes) = (type="image", source=(type="base64", media_type=mime, data=base64encode(bytes)))
wireimage(::Gemini, mime, bytes) = (inlineData=(mimeType=mime, data=base64encode(bytes)),)

pagebytes(asset::Asset) = read(ASSET_SOURCE[], asset)
pagebytes(bytes::Vector{UInt8}) = bytes

toolcontent(protocol, value) = tooloutput(value)
toolcontent(protocol, value::Output) = toolcontent(protocol, value.preview)
assetlabel(data) = ""
assetlabel(asset::Asset) = " Asset ID: $(asset.id)."
toolcontent(protocol, value::ImagePage) = (wiretext(protocol, value.note * assetlabel(value.data)), wireimage(protocol, value.mime, pagebytes(value.data)))
function toolcontent(protocol, value::ShellImage)
    text = tooloutput(value.output)
    images = Tuple(Iterators.flatten(toolcontent(protocol, page) for page in imagepages(value)))
    isempty(text) ? images : (wiretext(protocol, text), images...)
end
outputimages(value) = ()
outputimages(value::Output) = outputimages(value.preview)
outputimages(value::ImagePage) = (value,)
outputimages(value::ShellImage) = imagepages(value)
toolimages(protocol, event) = Tuple(Iterators.flatten(toolcontent(protocol, image) for result in event.results for image in outputimages(result.value)))

function wireasset(protocol, asset)
    label = "Attachment: $(asset.name) ($(asset.mime), ID $(asset.id))"
    if isimage(asset)
        (wiretext(protocol, label), wireimage(protocol, asset.mime, pagebytes(asset)))
    elseif asset.mime == "text/plain"
        (wiretext(protocol, label * "\n" * String(pagebytes(asset))),)
    else
        (wiretext(protocol, label),)
    end
end

function wireasset(protocol::Responses, asset, ::OpenAI)
    asset.mime == "application/pdf" ? ((type="input_file", filename=asset.name, file_data=dataurl(asset.mime, pagebytes(asset))),) : wireasset(protocol, asset)
end
wireasset(protocol, asset, route) = wireasset(protocol, asset)

function assetparts(protocol, message, route=protocol)
    parts = isempty(message.text) ? () : (wiretext(protocol, message.text),)
    (parts..., Iterators.flatten(wireasset(protocol, asset, route) for asset in message.files)...)
end

wiremessages(protocol, event::UserMessage{AttachedMessage}, history) = ((role="user", content=assetparts(protocol, event.content)),)
wiremessages(protocol::Gemini, event::UserMessage{AttachedMessage}, history) = ((role="user", parts=assetparts(protocol, event.content)),)
synthesized(::Gemini, event::FinalResponse) = ((role="model", parts=((text=event.content,),)),)

geminicall(call) = (functionCall=(id=string(call.id), name=string(call.name), args=call.arguments), thoughtSignature="skip_thought_signature_validator")
synthesized(::Gemini, event::ToolRequests) = ((role="model", parts=(((text=text,) for text in (event.content,) if text ≠ "")..., geminicall.(event.calls)...)),)
eventcalls(::Event) = ()
eventcalls(event::ToolRequests) = event.calls
callname(history, id) = last(Tuple(call.name for event in history for call in eventcalls(event) if call.id == id))
geminiresult(value) = value
geminiresult(value::Output) = geminiresult(value.preview)
geminiresult(value::Object) = jsoninput(tooloutput(value))
geminiresult(value::Asset) = assetresult(value)
geminiresult(value::Union{TextPage,ImagePage,ShellOutput,ShellImage}) = tooloutput(value)

function wiremessages(protocol::Gemini, event::ToolsCompleted, history)
    parts = map(result -> (functionResponse=(id=string(result.id), name=string(callname(history, result.id)), response=(result=geminiresult(result.value),)),), event.results)
    results = (role="user", parts=parts)
    images = toolimages(protocol, event)
    isempty(images) ? (results,) : (results, (role="user", parts=images))
end

toolschema(tool) = (name=string(tool.name), description=tool.description, parameters=tool.parameters)
@nospecializeinfer function requestbody(@nospecialize(request))
    model = getfield(request, :model)
    payload(Val(model.protocol), request)
end

@nospecializeinfer function payload(protocol, @nospecialize(request))
    body = requestbody(protocol, request)
    merge(hosted(body, request), getfield(request, :model).options, getfield(request, :options))
end
requestbody(protocol::Chat, request) = (; model=request.model.model, messages=((role="system", content=request.system), historymessages(protocol, request.history)...), tools=map(tool -> (type="function", var"function"=toolschema(tool)), request.tools), stream=true, stream_options=(include_usage=true,), responseoptions(protocol, request.model.thinking)...)
requestbody(protocol::Responses, request) = (; model=request.model.model, instructions=request.system, input=historymessages(protocol, request.history), tools=map(tool -> merge((type="function",), toolschema(tool)), request.tools), stream=true, store=false, include=("reasoning.encrypted_content",), responseoptions(protocol, request.model.thinking)...)
requestbody(protocol::Anthropic, request) = (; model=request.model.model, system=request.system, messages=historymessages(protocol, request.history), tools=map(tool -> (name=string(tool.name), description=tool.description, input_schema=tool.parameters), request.tools), max_tokens=providersettings(protocol).max_tokens, stream=true, responseoptions(protocol, request.model.thinking)...)
requestbody(protocol::Gemini, request) = (systemInstruction=(parts=((text=request.system,),),), contents=historymessages(protocol, request.history), tools=((functionDeclarations=toolschema.(request.tools),),))

requesturl(model::Model) = requesturl(Val(model.protocol), model)
endpointpath(model, path) = rstrip(model.endpoint, '/') * path
requesturl(::Chat, model) = endpointpath(model, "/chat/completions")
requesturl(::Union{Responses,OpenAI,OpenRouter}, model) = endpointpath(model, "/responses")
requesturl(::Anthropic, model) = endpointpath(model, "/messages")
requesturl(::Gemini, model) = endpointpath(model, "/models/$(model.model):streamGenerateContent?alt=sse")

usagevalues(input, output, cached=0, reasoning=0) = (; input, output, cached, reasoning)
usagedetail(usage, field, key) = get(asobject(get(usage, field, (;))), key, 0)
usagekeys(::Chat) = (:prompt_tokens, :completion_tokens, :prompt_tokens_details, :completion_tokens_details)
usagekeys(::Responses) = (:input_tokens, :output_tokens, :input_tokens_details, :output_tokens_details)
function normalizedusage(protocol::Union{Chat,Responses}, usage)
    input, output, read, written = usagekeys(protocol)
    usagevalues(get(usage, input, 0), get(usage, output, 0), usagedetail(usage, read, :cached_tokens), usagedetail(usage, written, :reasoning_tokens))
end
normalizedusage(::Anthropic, usage) = usagevalues(get(usage, :input_tokens, 0) + get(usage, :cache_read_input_tokens, 0) + get(usage, :cache_creation_input_tokens, 0), get(usage, :output_tokens, 0), get(usage, :cache_read_input_tokens, 0), usagedetail(usage, :output_tokens_details, :thinking_tokens))
normalizedusage(::Gemini, usage) = usagevalues(get(usage, :promptTokenCount, 0) + get(usage, :toolUsePromptTokenCount, 0), get(usage, :candidatesTokenCount, 0) + get(usage, :thoughtsTokenCount, 0), get(usage, :cachedContentTokenCount, 0), get(usage, :thoughtsTokenCount, 0))

function modelreply(protocol::Union{Chat,Responses}, response, blocks, content, calls)
    usage = asobject(get(response, :usage, nothing))
    details = asobject(get(usage, usagekeys(protocol)[3], nothing))
    billing = (; resolved_model=get(response, :model, nothing), usd=get(usage, :cost, nothing),
        cache_write=something(get(details, :cache_write_tokens, nothing), 0), context_window=get(response, :context_window, nothing))
    modelreply(content, calls, normalizedusage(protocol, usage), (; protocol=protocol isa Chat ? :chat : :responses, blocks, billing...))
end

function responseevent(protocol::Chat, response)
    message = first(response.choices).message
    calls = Tuple(ToolCall(Symbol(call.id), Symbol(call.var"function".name), jsoninput(call.var"function".arguments)) for call in asitems(get(message, :tool_calls, ())))
    modelreply(protocol, response, (message,), astext(get(message, :content, "")) * astext(get(message, :refusal, "")), calls)
end

function responseevent(protocol::Responses, response)
    calls = Tuple(ToolCall(Symbol(block.call_id), Symbol(block.name), jsoninput(block.arguments)) for block in response.output if block.type == "function_call")
    parts = (part for block in response.output for part in get(block, :content, ()) if get(part, :type, "") ∈ ("output_text", "refusal"))
    modelreply(protocol, response, response.output, citedtext(parts), calls)
end

function responseevent(protocol::Anthropic, response)
    calls = Tuple(ToolCall(Symbol(block.id), Symbol(block.name), block.input) for block in response.content if block.type == "tool_use")
    content = citedtext(block for block in response.content if block.type == "text")
    usage = get(response, :usage, (;))
    native = (protocol=:anthropic, blocks=((role="assistant", content=response.content),), stop_reason=get(response, :stop_reason, nothing), cache_write=get(usage, :cache_creation_input_tokens, 0))
    modelreply(content, calls, normalizedusage(protocol, usage), native)
end

function responseevent(protocol::Gemini, response)
    candidate = first(response.candidates)
    content = candidate.content
    calls = Tuple(ToolCall(Symbol(get(() -> "call_$(uuid4())", part.functionCall, :id)), Symbol(part.functionCall.name), get(part.functionCall, :args, (;))) for part in content.parts if haskey(part, :functionCall))
    text = join(get(part, :text, "") for part in content.parts if !get(part, :thought, false))
    grounding = get(candidate, :groundingMetadata, (;))
    sources = ((; url=chunk.web.uri, chunk.web.title) for chunk in get(grounding, :groundingChunks, ()) if haskey(chunk, :web))
    modelreply(cite(text, sources), calls, normalizedusage(protocol, get(response, :usageMetadata, (;))), (protocol=:gemini, blocks=(content,), grounding))
end

chatdeltas(chunk) = (choice.delta for choice in get(chunk, :choices, ()) if choice.index == 0)
function streamdeltas(::Chat, chunk)
    deltas = chatdeltas(chunk)
    text = Tuple(StreamDelta(kind, text) for delta in deltas for (key, kind) in ((:content, :text), (:refusal, :text), (:reasoning_content, :reasoning)) for text in (astext(get(delta, key, "")),) if text ≠ "")
    arguments = Tuple(StreamDelta(:arguments, text) for delta in deltas for call in asitems(get(delta, :tool_calls, ())) for text in (get(get(call, :function, (;)), :arguments, ""),) if text ≠ "")
    (text..., arguments...)
end
streamdeltas(::Responses, chunk) = responsedeltas(Val(Symbol(chunk.type)), chunk)
responsedeltas(kind, chunk) = ()
responsedeltas(::Union{Val{Symbol("response.output_text.delta")},Val{Symbol("response.refusal.delta")}}, chunk) = (StreamDelta(:text, chunk.delta),)
responsedeltas(::Val{Symbol("response.reasoning_summary_text.delta")}, chunk) = (StreamDelta(:reasoning, chunk.delta),)
responsedeltas(::Val{Symbol("response.function_call_arguments.delta")}, chunk) = (StreamDelta(:arguments, chunk.delta),)
streamdeltas(::Anthropic, chunk) = claudedeltas(Val(Symbol(get(chunk, :type, ""))), chunk)
claudedeltas(kind, chunk) = ()
claudedeltas(::Val{:content_block_delta}, chunk) = Tuple(StreamDelta(kind, text) for (key, kind) in ((:text, :text), (:thinking, :reasoning), (:partial_json, :arguments)) for text in (get(chunk.delta, key, ""),) if text ≠ "")
geminicandidates(chunk) = (part for candidate in get(chunk, :candidates, ()) if get(candidate, :index, 0) == 0 for part in get(get(candidate, :content, (;)), :parts, ()))
streamdeltas(::Gemini, chunk) = Tuple(StreamDelta(ifelse(get(part, :thought, false), :reasoning, :text), part.text) for part in geminicandidates(chunk) if haskey(part, :text))

fragmentfield(key, values) = last(values)
fragmentfield(::Union{Val{:content},Val{:reasoning_content},Val{:refusal},Val{:arguments},Val{:name},Val{:id}}, values) = join(astext.(values))
fragmentfield(::Val{:function}, values) = mergefragments(values)
fragmentfield(::Val{:tool_calls}, values) = mergecalls(Tuple(Iterators.flatten(asitems.(values))))
mergefragments(values) = (; (key => fragmentfield(Val(key), Tuple(value[key] for value in values if haskey(value, key))) for key in unique(collect(Iterators.flatten(keys.(values)))))...)
mergecalls(values) = Tuple((; (key => value for (key, value) in pairs(mergefragments(filter(call -> call.index == index, values))) if key ≠ :index)...) for index in sort(unique([call.index for call in values])))

function streamresponse(::Chat, chunks)
    deltas = Tuple(delta for chunk in chunks for delta in chatdeltas(chunk))
    usage = merge((;), (asobject(get(chunk, :usage, (;))) for chunk in chunks)...)
    model = isempty(chunks) ? nothing : get(first(chunks), :model, nothing)
    (choices=((message=merge((role="assistant", content=""), mergefragments(deltas)),),), usage=usage, model)
end

function streamresponse(::Responses, chunks)
    response = last(chunk.response for chunk in chunks if chunk.type ∈ RESPONSE_TERMINALS)
    items = Dict{Int,NamedTuple}(chunk.output_index + 1 => symbolkeys(chunk.item) for chunk in chunks if chunk.type == "response.output_item.done")
    for (index, item) in pairs(response.output)
        items[index] = symbolkeys(item)
    end
    responseoutput(response, (items[index] for index in sort!(collect(keys(items)))))
end

responseoutput(response, items) = merge(response, (; output=Tuple(items)))
responseoutput(response::JSON.Object, items) = setindex!(copy(response), collect(NamedTuple, items), "output")

claudefragments(chunks, index) = Tuple(chunk.delta for chunk in chunks if get(chunk, :type, "") == "content_block_delta" && chunk.index == index)
claudeblock(start, deltas) = claudeblock(Val(Symbol(start.type)), start, deltas)
claudeblock(kind, start, deltas) = start
function claudeblock(::Val{:text}, start, deltas)
    text = get(start, :text, "") * join(get(delta, :text, "") for delta in deltas)
    citations = (asitems(get(start, :citations, ()))..., (delta.citation for delta in deltas if haskey(delta, :citation))...)
    merge(start, (; text), (; (key => value for (key, value) in pairs((; citations)) if value ≠ ())...))
end
claudeblock(::Val{:thinking}, start, deltas) = merge(start, (thinking=get(start, :thinking, "") * join(get(delta, :thinking, "") for delta in deltas), signature=get(start, :signature, "") * join(get(delta, :signature, "") for delta in deltas)))
toolinput(initial, ::Tuple{}) = initial
toolinput(initial, fragments::Tuple) = jsoninput(join(fragments))
claudeblock(::Union{Val{:tool_use},Val{:server_tool_use}}, start, deltas) = merge(start, (input=toolinput(start.input, Tuple(delta.partial_json for delta in deltas if haskey(delta, :partial_json) && delta.partial_json ≠ "")),))

function streamresponse(::Anthropic, chunks)
    content = Tuple(claudeblock(chunk.content_block, claudefragments(chunks, chunk.index)) for chunk in chunks if chunk.type == "content_block_start")
    usage = merge((;), (get(get(chunk, :message, chunk), :usage, (;)) for chunk in chunks)...)
    message = merge((;), (chunk.delta for chunk in chunks if chunk.type == "message_delta")...)
    (; message..., content, usage)
end

function streamresponse(::Gemini, chunks)
    parts = Tuple(part for chunk in chunks for part in geminicandidates(chunk))
    usageMetadata = merge((;), (get(chunk, :usageMetadata, (;)) for chunk in chunks)...)
    grounding = merge((;), (candidate.groundingMetadata for chunk in chunks for candidate in get(chunk, :candidates, ()) if get(candidate, :index, 0) == 0 && haskey(candidate, :groundingMetadata))...)
    (candidates=((content=(role="model", parts=parts), groundingMetadata=grounding),), usageMetadata=usageMetadata)
end

streamheaders(headers...) = ["Content-Type" => "application/json", "Accept" => "text/event-stream", headers...]

@nospecializeinfer provider(@nospecialize(request), emit) = provider(Val(request.model.protocol), request, emit)

function receiver(reduce, emit, parse=jsoninput)
    event -> if event.data ∉ ("", "[DONE]")
        foreach(emit, reduce(parse(event.data)))
    end
end

function streamreply(protocol, request, emit, url, headers)
    chunks = NamedTuple[]
    receive = receiver(emit) do chunk
        push!(chunks, chunk)
        streamdeltas(protocol, chunk)
    end
    HTTP.post(url; headers=streamheaders(headers...), body=JSON.json(payload(protocol, request)), sse_callback=receive, cookies=false, redirect=false, retry=false)
    responseevent(protocol, streamresponse(protocol, chunks))
end

struct Provider <: Component end
implementation(::Provider) = provider

componenttitle(::Type{Provider}) = "Model provider"
