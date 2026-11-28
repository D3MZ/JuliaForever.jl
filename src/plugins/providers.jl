# Protocol references: https://developers.openai.com/api/reference/resources/chat
# https://developers.openai.com/api/reference/resources/responses
# https://platform.claude.com/docs/en/build-with-claude/streaming
# https://aistudio.google.com/api-reference/generate-content

defaultendpoint(::Val{:chat}) = "https://api.openai.com/v1"
defaultendpoint(::Val{:responses}) = "https://api.openai.com/v1"
defaultendpoint(::Val{:anthropic}) = "https://api.anthropic.com/v1"
defaultendpoint(::Val{:gemini}) = "https://generativelanguage.googleapis.com/v1beta"

Base.@kwdef struct Model
    protocol::Symbol = :chat
    model::String = ""
    endpoint::String = defaultendpoint(Val(protocol))
    options::NamedTuple = (;)
end

credentialname(::Val{:chat}) = "OPENAI_API_KEY"
credentialname(::Val{:responses}) = "OPENAI_API_KEY"
credentialname(::Val{:anthropic}) = "ANTHROPIC_API_KEY"
credentialname(::Val{:gemini}) = "GEMINI_API_KEY"
credentialname(::Val{:none}) = ""

Base.@kwdef struct Authentication
    protocol::Symbol = :chat
    environment::String = credentialname(Val(protocol))
    token::Union{Nothing,String} = nothing
end

credential(::Nothing, environment) = ENV[environment]
credential(token::String, environment) = token
authheaders(authentication::Authentication) = authheaders(Val(authentication.protocol), authentication)
authheaders(::Val{:none}, authentication::Authentication) = ()
authheaders(protocol, authentication::Authentication) = authheaders(protocol, credential(authentication.token, authentication.environment))
authheaders(::Union{Val{:chat},Val{:responses}}, token::String) = ("Authorization" => "Bearer $token",)
authheaders(::Val{:anthropic}, token::String) = ("x-api-key" => token, "anthropic-version" => "2023-06-01")
authheaders(::Val{:gemini}, token::String) = ("x-goog-api-key" => token,)

jsonsnapshot(value::AbstractDict) = (; (Symbol(key) => jsonsnapshot(entry) for (key, entry) in pairs(value))...)
jsonsnapshot(value::AbstractVector) = Tuple(jsonsnapshot.(value))
jsonsnapshot(value) = value
jsoninput(value::AbstractString) = jsonsnapshot(JSON.parse(value))
tooloutput(value::AbstractString) = value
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
wiremessages(protocol, event::Union{FinalResponse,ToolRequests}, history) = assistantmessages(protocol, event, event.native)
assistantmessages(protocol, event, ::Nothing) = synthesized(protocol, event)
assistantmessages(protocol, event, native::NamedTuple) = nativeblocks(protocol, Val(native.protocol), native.blocks, event)
nativeblocks(::Val{P}, ::Val{P}, blocks, event) where P = blocks
nativeblocks(protocol, other, blocks, event) = synthesized(protocol, event)
historymessages(protocol, history) = Tuple(Iterators.flatten(wiremessages(protocol, event, history[begin:index]) for (index, event) in enumerate(history)))

chatcall(call) = (id=string(call.id), type="function", var"function"=(name=string(call.name), arguments=JSON.json(call.arguments)))
synthesized(::Val{:chat}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Val{:chat}, event::ToolRequests) = ((role="assistant", content=event.content, tool_calls=chatcall.(event.calls)),)
wiremessages(::Val{:chat}, event::ToolsCompleted, history) = map(result -> (role="tool", tool_call_id=string(result.id), content=tooloutput(result.value)), event.results)

responsecall(call) = (type="function_call", call_id=string(call.id), name=string(call.name), arguments=JSON.json(call.arguments))
synthesized(::Val{:responses}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Val{:responses}, event::ToolRequests) = (((role="assistant", content=text) for text in (event.content,) if text ≠ "")..., responsecall.(event.calls)...)
wiremessages(::Val{:responses}, event::ToolsCompleted, history) = map(result -> (type="function_call_output", call_id=string(result.id), output=tooloutput(result.value)), event.results)

claudecall(call) = (type="tool_use", id=string(call.id), name=string(call.name), input=call.arguments)
synthesized(::Val{:anthropic}, event::FinalResponse) = ((role="assistant", content=event.content),)
synthesized(::Val{:anthropic}, event::ToolRequests) = ((role="assistant", content=(((type="text", text=text) for text in (event.content,) if text ≠ "")..., claudecall.(event.calls)...)),)
wiremessages(::Val{:anthropic}, event::ToolsCompleted, history) = ((role="user", content=map(result -> (type="tool_result", tool_use_id=string(result.id), content=tooloutput(result.value)), event.results)),)

geminiparts(content::AbstractString) = ((text=content,),)
geminiparts(content::Tuple) = content
wiremessages(::Val{:gemini}, event::UserMessage, history) = ((role="user", parts=geminiparts(event.content)),)
synthesized(::Val{:gemini}, event::FinalResponse) = ((role="model", parts=((text=event.content,),)),)
# Imported tool history has no native signature: https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/thinking/thought-signatures
geminicall(call) = (functionCall=(id=string(call.id), name=string(call.name), args=call.arguments), thoughtSignature="skip_thought_signature_validator")
synthesized(::Val{:gemini}, event::ToolRequests) = ((role="model", parts=(((text=text,) for text in (event.content,) if text ≠ "")..., geminicall.(event.calls)...)),)
eventcalls(::Event) = ()
eventcalls(event::ToolRequests) = event.calls
callname(history, id) = last(Tuple(call.name for event in history for call in eventcalls(event) if call.id == id))
wiremessages(::Val{:gemini}, event::ToolsCompleted, history) = ((role="user", parts=map(result -> (functionResponse=(id=string(result.id), name=string(callname(history, result.id)), response=(result=result.value,)),), event.results)),)

toolschema(tool) = (name=string(tool.name), description=tool.description, parameters=tool.parameters)
requestbody(request) = merge(requestbody(Val(request.model.protocol), request), request.model.options, get(request, :options, (;)))
requestbody(protocol::Val{:chat}, request) = (model=request.model.model, messages=((role="system", content=request.system), historymessages(protocol, request.history)...), tools=map(tool -> (type="function", var"function"=toolschema(tool)), request.tools), stream=true, stream_options=(include_usage=true,))
requestbody(protocol::Val{:responses}, request) = (model=request.model.model, instructions=request.system, input=historymessages(protocol, request.history), tools=map(tool -> merge((type="function",), toolschema(tool)), request.tools), stream=true, store=false, include=("reasoning.encrypted_content",))
requestbody(protocol::Val{:anthropic}, request) = (model=request.model.model, system=request.system, messages=historymessages(protocol, request.history), tools=map(tool -> (name=string(tool.name), description=tool.description, input_schema=tool.parameters), request.tools), max_tokens=4096, stream=true)
requestbody(protocol::Val{:gemini}, request) = (systemInstruction=(parts=((text=request.system,),),), contents=historymessages(protocol, request.history), tools=((functionDeclarations=toolschema.(request.tools),),))

requesturl(model::Model) = requesturl(Val(model.protocol), model)
requesturl(::Val{:chat}, model) = model.endpoint * "/chat/completions"
requesturl(::Val{:responses}, model) = model.endpoint * "/responses"
requesturl(::Val{:anthropic}, model) = model.endpoint * "/messages"
requesturl(::Val{:gemini}, model) = model.endpoint * "/models/$(model.model):streamGenerateContent?alt=sse"

usagevalues(input, output, cached=0, reasoning=0) = (; input, output, cached, reasoning)
normalizedusage(::Val{:chat}, usage) = usagevalues(get(usage, :prompt_tokens, 0), get(usage, :completion_tokens, 0), get(asobject(get(usage, :prompt_tokens_details, (;))), :cached_tokens, 0), get(asobject(get(usage, :completion_tokens_details, (;))), :reasoning_tokens, 0))
normalizedusage(::Val{:responses}, usage) = usagevalues(get(usage, :input_tokens, 0), get(usage, :output_tokens, 0), get(get(usage, :input_tokens_details, (;)), :cached_tokens, 0), get(get(usage, :output_tokens_details, (;)), :reasoning_tokens, 0))
normalizedusage(::Val{:anthropic}, usage) = usagevalues(get(usage, :input_tokens, 0) + get(usage, :cache_read_input_tokens, 0) + get(usage, :cache_creation_input_tokens, 0), get(usage, :output_tokens, 0), get(usage, :cache_read_input_tokens, 0), get(asobject(get(usage, :output_tokens_details, (;))), :thinking_tokens, 0))
normalizedusage(::Val{:gemini}, usage) = usagevalues(get(usage, :promptTokenCount, 0) + get(usage, :toolUsePromptTokenCount, 0), get(usage, :candidatesTokenCount, 0) + get(usage, :thoughtsTokenCount, 0), get(usage, :cachedContentTokenCount, 0), get(usage, :thoughtsTokenCount, 0))

function responseevent(protocol::Val{:chat}, response)
    message = first(response.choices).message
    calls = Tuple(ToolCall(Symbol(call.id), Symbol(call.var"function".name), jsoninput(call.var"function".arguments)) for call in asitems(get(message, :tool_calls, ())))
    modelreply(astext(get(message, :content, "")) * astext(get(message, :refusal, "")), calls, normalizedusage(protocol, asobject(get(response, :usage, (;)))), (protocol=:chat, blocks=(message,)))
end

function responseevent(protocol::Val{:responses}, response)
    calls = Tuple(ToolCall(Symbol(block.call_id), Symbol(block.name), jsoninput(block.arguments)) for block in response.output if block.type == "function_call")
    content = join(get(part, :text, get(part, :refusal, "")) for block in response.output for part in get(block, :content, ()) if get(part, :type, "") ∈ ("output_text", "refusal"))
    modelreply(content, calls, normalizedusage(protocol, get(response, :usage, (;))), (protocol=:responses, blocks=response.output))
end

function responseevent(protocol::Val{:anthropic}, response)
    calls = Tuple(ToolCall(Symbol(block.id), Symbol(block.name), block.input) for block in response.content if block.type == "tool_use")
    content = join(block.text for block in response.content if block.type == "text")
    modelreply(content, calls, normalizedusage(protocol, get(response, :usage, (;))), (protocol=:anthropic, blocks=((role="assistant", content=response.content),)))
end

function responseevent(protocol::Val{:gemini}, response)
    content = first(response.candidates).content
    calls = Tuple(ToolCall(Symbol(get(part.functionCall, :id, "call_$index")), Symbol(part.functionCall.name), get(part.functionCall, :args, (;))) for (index, part) in enumerate(content.parts) if haskey(part, :functionCall))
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
    (choices=((message=merge((role="assistant", content=""), mergefragments(deltas)),),), usage=usage)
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

function provider(request, emit)
    protocol, chunks = Val(request.model.protocol), Any[]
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
