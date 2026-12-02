# Keep the event name for serialized journals from the former Pi bridge.
struct ChatGPTFailure <: Event
    message::String
end
nextactions(::ChatGPTFailure) = ()
eventlabel(::ChatGPTFailure) = "Model error"
eventtext(event::ChatGPTFailure) = event.message

subscriptionmodelid(model) = replace(model, r"^openai/" => "")
subscription(::Val) = false
subscription(::Union{Val{:chatgpt},Val{:codex}}) = true
subscription(model::Model) = subscription(Val(model.protocol))

defaultendpoint(::Val{:chatgpt}) = ""
requesturl(::Val{:chatgpt}, _) = CHATGPT_RESOURCE * "/responses"
credentialname(::Val{:chatgpt}) = ""
authheaders(::Val{:chatgpt}, ::Authentication) = ()

function provider(::Val{:chatgpt}, request, emit; authpath=chatgptauthpath(), post=HTTP.post, stream=HTTP.post)
    isempty(request.model.endpoint) || return ChatGPTFailure("Custom endpoints are not supported in ChatGPT subscription mode.")
    try
        credential = chatgptcredential(authpath; post)
        reply = responsesstream(request, emit, ("Authorization" => "Bearer $(credential.access)",); post=stream)
        reply === :unauthorized || return reply
        fresh = chatgptcredential(authpath; rejected=credential.access, post)
        reply = responsesstream(request, emit, ("Authorization" => "Bearer $(fresh.access)",); post=stream)
        reply === :unauthorized ? ChatGPTFailure("ChatGPT authorization failed. Run `jf login` to sign in again.") : reply
    catch error
        error isa ChatGPTAuthError || rethrow()
        ChatGPTFailure(error.message)
    end
end
