const ChatGPT = Val{:chatgpt}

include("auth.jl")

# Keep the event name for serialized journals from the former Pi bridge.
struct ChatGPTFailure <: Failure
    message::String
end
eventlabel(::ChatGPTFailure) = "Model error"

defaultendpoint(::ChatGPT) = ""
requesturl(::ChatGPT, _) = CHATGPT_RESOURCE * "/responses"
credentialname(::ChatGPT) = ""
authheaders(::ChatGPT, ::Authentication) = ()

modelentries(::ChatGPT, page) = get(page, "models", get(page, "data", nothing))
listmodel(::ChatGPT, row) = get(row, "visibility", "list") == "list" && get(row, "supported_in_api", true) === true
modelid(::ChatGPT, row) = get(row, "slug", get(row, "id", nothing))
modelentry(::ChatGPT, row, id) = ModelEntry(id, modelefforts(row, "supported_reasoning_levels", "effort"), something(get(row, "default_reasoning_level", nothing), "off"))

function modelcatalogue(protocol::ChatGPT, agent)
    credential = chatgptcredential()
    httpmodels(protocol, CHATGPT_RESOURCE * "/models", ("Authorization" => "Bearer $(credential.access)",))
end

Base.@nospecializeinfer function provider(::ChatGPT, @nospecialize(request), emit; authpath=chatgptauthpath(), post=HTTP.post, stream=HTTP.post)
    isempty(getfield(request, :model).endpoint) || return ChatGPTFailure("Custom endpoints are not supported in ChatGPT subscription mode.")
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
