const PI_BRIDGE_FILE = joinpath(@__DIR__, "chatgpt.mjs")
include_dependency(PI_BRIDGE_FILE)
const PI_BRIDGE = read(PI_BRIDGE_FILE, String)

struct ChatGPTFailure <: Event
    message::String
end
nextactions(::ChatGPTFailure) = ()
eventlabel(::ChatGPTFailure) = "Model error"
eventtext(event::ChatGPTFailure) = event.message

pimessage(content) = (; role="user", content, timestamp=0)
pitext(text) = (; type="text", text)
picall(call) = (; type="toolCall", id=string(call.id), name=string(call.name), call.arguments)
piassistant(event, calls) = (; role="assistant", api="openai-responses", provider="imported", model="imported", timestamp=0,
    content=((isempty(event.content) ? () : (pitext(event.content),))..., calls...),
    stopReason=isempty(calls) ? "stop" : "toolUse", usage=(input=0, output=0, cacheRead=0, cacheWrite=0, totalTokens=0))

Base.@nospecializeinfer pihistory(@nospecialize(history::Tuple)) = pihistory!(Any[], Dict{Symbol,String}(), history)

Base.@nospecializeinfer function pihistory!(messages, names, @nospecialize(history::Tuple))
    for i in 1:length(history)
        event = history[i]
        if event isa UserMessage
            push!(messages, pimessage(event.content))
        elseif event isa Union{ToolRequests,FinalResponse}
            calls = event isa ToolRequests ? event.calls : ()
            foreach(call -> (names[call.id] = string(call.name)), calls)
            if event.native isa NamedTuple && get(event.native, :protocol, nothing) === :chatgpt
                append!(messages, event.native.blocks)
            else
                push!(messages, piassistant(event, picall.(calls)))
            end
        elseif event isa ToolsCompleted
            for result in event.results
                haskey(names, result.id) || continue
                isError = result.value isa NamedTuple && haskey(result.value, :error)
                push!(messages, (; role="toolResult", toolCallId=string(result.id), toolName=names[result.id], content=(pitext(tooloutput(result.value)),), isError, timestamp=0))
            end
        end
    end
    messages
end

pimodelid(model) = replace(model, r"^openai/" => "")

function pireply(response; context_window=nothing, model_id=get(response, :model, nothing))
    any(part -> haskey(part, :argumentsError), response.content) && return ChatGPTFailure("The model returned an invalid tool request.")
    calls = Tuple(ToolCall(Symbol(part.id), Symbol(part.name), part.arguments) for part in response.content if part.type == "toolCall")
    content = join(part.text for part in response.content if part.type == "text")
    usage = response.usage
    modelreply(content, calls, usagevalues(usage.input + usage.cacheRead + usage.cacheWrite, usage.output, usage.cacheRead, get(usage, :reasoning, 0)), (protocol=:chatgpt, blocks=(response,), context_window, model_id))
end

function pinode()
    managed = joinpath(get(ENV, "XDG_DATA_HOME", joinpath(homedir(), ".local", "share")), "pi-node", "current", "bin", "node")
    isfile(managed) ? managed : Sys.which("node")
end

function chatgptstream(node, model, thinking, context, access, emit)
    # The SDK gets only a bearer for this request over stdin, never the refresh
    # token or the path to any credential store.
    packet = IOBuffer(JSON.json((; model, thinking, context, access)))
    command = `$node --no-warnings --input-type=module --eval $PI_BRIDGE`
    try
        open(pipeline(command; stdin=packet, stderr=devnull), "r") do stream
            streamed = false
            for line in eachline(stream)
                event = jsoninput(line)
                if event.kind == "text"
                    streamed = true
                    emit(StreamDelta(:text, event.text))
                elseif event.kind == "reply"
                    return pireply(event.message; context_window=get(event, :contextWindow, nothing), model_id=model)
                elseif event.kind == "unauthorized"
                    return streamed ? ChatGPTFailure("ChatGPT authorization failed.") : :unauthorized
                elseif event.kind == "error"
                    return ChatGPTFailure(event.message)
                end
            end
            ChatGPTFailure("The ChatGPT subscription bridge closed without a reply.")
        end
    catch error
        error isa InterruptException && rethrow()
        ChatGPTFailure("The ChatGPT subscription bridge failed. Check your Node.js and Pi installation.")
    end
end

Base.@nospecializeinfer function provider(::Val{:chatgpt}, @nospecialize(request), emit; authpath=chatgptauthpath(), post=HTTP.post)
    isempty(request.model.endpoint) || return ChatGPTFailure("Custom endpoints are not supported in ChatGPT subscription mode.")
    try
        credential = chatgptcredential(authpath; post)
        node = pinode()
        node === nothing && return ChatGPTFailure("Node.js is required for ChatGPT subscription inference.")
        model, thinking = pimodelid(request.model.model), request.model.thinking
        context = (; systemPrompt=request.system, messages=pihistory(request.history), tools=map(toolschema, request.tools))
        reply = chatgptstream(node, model, thinking, context, credential.access, emit)
        reply === :unauthorized || return reply
        fresh = chatgptcredential(authpath; rejected=credential.access, post)
        reply = chatgptstream(node, model, thinking, context, fresh.access, emit)
        reply === :unauthorized ? ChatGPTFailure("ChatGPT authorization failed. Run `jf login` to sign in again.") : reply
    catch error
        error isa ChatGPTAuthError || rethrow()
        ChatGPTFailure(error.message)
    end
end
