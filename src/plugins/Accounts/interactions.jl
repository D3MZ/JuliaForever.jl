requesturl(::Interactions, model) = endpointpath(model, Val(model.protocol) isa Ultra ? "/interactions:createPerUserQuota" : "/interactions")
wireimage(::Interactions, mime, bytes) = (; type="image", mime_type=mime, data=base64encode(bytes))
wiremessages(protocol::Interactions, event::UserMessage, history) = ((type="user_input", content=(wiretext(protocol, event.content),)),)
wiremessages(protocol::Interactions, event::UserMessage{AttachedMessage}, history) = ((type="user_input", content=assetparts(protocol, event.content)),)
function wiremessages(protocol::Interactions, event::ToolsCompleted, history)
    map(event.results) do result
        (; type="function_result", call_id=string(result.id), name=string(callname(history, result.id)), result=toolcontent(protocol, result.value))
    end
end
synthesized(protocol::Interactions, event::FinalResponse) = ((type="model_output", content=(wiretext(protocol, event.content),)),)
function synthesized(protocol::Interactions, event::ToolRequests)
    calls = ((type="function_call", id=string(call.id), name=string(call.name), arguments=call.arguments) for call in event.calls)
    ((type="thought", signature="skip_thought_signature_validator"), calls...)
end

effortfields(::Interactions, effort) = (; generation_config=(thinking_level=effort, thinking_summaries="auto"))
function requestbody(protocol::Interactions, request)
    tools = map(tool -> (; type="function", toolschema(tool)...), request.tools)
    (; model=request.model.model, system_instruction=request.system, input=historymessages(protocol, request.history), tools,
        stream=true, store=false, responseoptions(protocol, request.model.thinking)...)
end

streamdeltas(::Interactions, chunk) = chunk.event_type == "step.delta" ? stepdeltas(Val(Symbol(chunk.delta.type)), chunk.delta) : ()
stepdeltas(kind, delta) = ()
stepdeltas(::Val{:text}, delta) = (StreamDelta(:text, delta.text),)
stepdeltas(::Val{:thought_summary}, delta) = (StreamDelta(:reasoning, delta.content.text),)
stepdeltas(::Val{:arguments_delta}, delta) = (StreamDelta(:arguments, delta.arguments),)

function interactionstep(::Val{:model_output}, step, deltas)
    text = join(delta.text for delta in deltas if delta.type == "text")
    annotations = Tuple(annotation for delta in deltas for annotation in get(delta, :annotations, ()))
    fields = isempty(annotations) ? (;) : (; annotations)
    (; step.type, content=((; type="text", text, fields...),))
end
interactionstep(::Union{Val{:google_search_call},Val{:google_search_result}}, step, deltas) = merge(step, deltas...)
interactionstep(::Val{:thought}, step, deltas) = (; type=step.type, signature=get(step, :signature, "") * join(delta.signature for delta in deltas if delta.type == "thought_signature"))
function interactionstep(::Val{:function_call}, step, deltas)
    fragments = Tuple(delta.arguments for delta in deltas if delta.type == "arguments_delta")
    (; step.type, step.name, step.id, arguments=toolinput(get(step, :arguments, (;)), fragments))
end

function streamresponse(::Interactions, chunks)
    output = Tuple(interactionstep(Val(Symbol(start.step.type)), start.step,
        (part.delta for part in chunks if part.event_type == "step.delta" && part.index == start.index))
        for start in chunks if start.event_type == "step.start")
    usage = only(chunk.interaction.usage for chunk in chunks if chunk.event_type == "interaction.completed")
    (; output, usage)
end

function responseevent(::Interactions, response)
    (; output, usage) = response
    thought = get(usage, :total_thought_tokens, 0)
    counts = usagevalues(usage.total_input_tokens, get(usage, :total_output_tokens, 0) + thought, get(usage, :total_cached_tokens, 0), thought)
    calls = Tuple(ToolCall(Symbol(block.id), Symbol(block.name), block.arguments) for block in output if block.type == "function_call")
    content = citedtext(part for block in output if block.type == "model_output" for part in block.content)
    modelreply(content, calls, counts, (protocol=:interactions, blocks=output))
end
