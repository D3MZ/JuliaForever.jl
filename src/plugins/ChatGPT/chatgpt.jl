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
function modelentry(::ChatGPT, row, id)
    levels = modelefforts(get(row, "supported_reasoning_levels", nothing), level -> level isa AbstractDict ? get(level, "effort", nothing) : level)
    ModelEntry(id, levels, advertisedeffort(get(row, "default_reasoning_level", nothing)))
end

# Claims scope the local cache only; the provider still authorizes requests.
function cataloguesubject(access)
    subject = catalogueio() do
        parts = split(access, '.'; limit=3)
        payload = rpad(replace(parts[2], '-' => '+', '_' => '/'), 4 * cld(ncodeunits(parts[2]), 4), '=')
        claims = JSON.parse(base64decode(payload))
        (claims["iss"], claims["sub"], claims["scope"])
    end
    something(subject, access)
end

function modelcatalogue(protocol::ChatGPT, agent)
    path = chatgptauthpath()
    current = readchatgptcredential(path)
    policy = cataloguepolicy(agent.settings)
    url = CHATGPT_RESOURCE * "/models"
    cachedcatalogue(policy, (:chatgpt, url, path, current.client_id, cataloguesubject(current.access))) do
        credential = chatgptcredential(path)
        httpmodels(protocol, url, ["Authorization" => "Bearer $(credential.access)"], policy)
    end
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
