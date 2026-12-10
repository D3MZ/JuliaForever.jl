const ChatGPT = Val{:chatgpt}

include("auth.jl")

struct ChatGPTFailure <: Failure
    message::String
end
eventlabel(::ChatGPTFailure) = "Model error"

defaultendpoint(::ChatGPT) = ""
requesturl(::ChatGPT, _) = CHATGPT_RESOURCE * "/responses"
credentialname(::ChatGPT) = ""
authheaders(::ChatGPT, ::Authentication) = ()

modelentries(::ChatGPT, page) = get(page, "models", get(page, "data", ()))
listmodel(::ChatGPT, row) = get(row, "visibility", "list") == "list" && get(row, "supported_in_api", true) === true
modelid(::ChatGPT, row) = get(row, "slug", get(row, "id", ""))
modelentry(::ChatGPT, row, id) = ModelEntry(id, modelefforts(row, "supported_reasoning_levels", "effort"), something(get(row, "default_reasoning_level", nothing), "off"))

function modelcatalogue(protocol::ChatGPT, agent)
    credential = chatgptcredential()
    httpmodels(protocol, CHATGPT_RESOURCE * "/models", bearerheaders(credential.access))
end

@nospecializeinfer provider(::ChatGPT, @nospecialize(request), emit; options...) = isempty(getfield(request, :model).endpoint) ? chatgptresponse(request, emit; options...) : ChatGPTFailure("Custom endpoints are not supported in ChatGPT subscription mode.")

@nospecializeinfer function chatgptresponse(@nospecialize(request), emit; authpath=chatgptauthpath(), post=HTTP.post, stream=HTTP.post)
    try
        credential = chatgptcredential(authpath; post)
        reply = responsesstream(request, emit, bearerheaders(credential.access); post=stream)
        if reply === :unauthorized
            fresh = chatgptcredential(authpath; rejected=credential.access, post)
            reply = responsesstream(request, emit, bearerheaders(fresh.access); post=stream)
        end
        reply === :unauthorized ? ChatGPTFailure("ChatGPT authorization failed. Run `jf login` to sign in again.") : reply
    catch error
        error isa ChatGPTAuthError || rethrow()
        ChatGPTFailure(error.message)
    end
end

modelcatalogueerror(error::ChatGPTAuthError) = ModelCatalogue(error.message)
