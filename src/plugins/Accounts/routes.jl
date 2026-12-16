function registrycatalogue(name, policy)
    url = ACCOUNT_SETTINGS.registry
    cachedcatalogue(policy, (url, name)) do
        response = HTTP.get(url; cookies=false, retry=false, redirect=false, connect_timeout=policy.connect_timeout_seconds, request_timeout=policy.request_timeout_seconds)
        models = JSON.parse(response.body)[name]["models"]
        ModelCatalogue([ModelEntry(id) for (id, model) in models if model["tool_call"] && get(model, "status", "") != "deprecated"])
    end
end

modelcatalogue(route::Ultra, agent) = ModelCatalogue(ModelEntry.(collect(oauth(route).models)))
function modelcatalogue(route::OpenCode, agent)
    modelcatalogue(route, agent.settings.model, (), cataloguepolicy(agent.settings))
end
function modelcatalogue(route::OpenCode, model, headers, policy)
    url = endpointpath(model, "/v1/models")
    cachedcatalogue(() -> httpmodels(route, url, (); policy), policy, (model.protocol, url))
end

const OPENCODE_APIS = Dict("chat-completions" => :chat, "responses" => :responses, "messages" => :anthropic, "interactions" => :interactions)
listmodel(::OpenCode, row) = row["type"] == "chat" && row["capabilities"]["tools"]["supported"] && haskey(OPENCODE_APIS, row["recommended_api"])
function modelentry(::OpenCode, row, id)
    reasoning = get(row["capabilities"], "reasoning", Dict())
    ModelEntry(id, modelefforts(get(reasoning, "effort", nothing)), "", OPENCODE_APIS[row["recommended_api"]])
end

function copilotendpoint(headers)
    token = only(last(pair) for pair in headers if first(pair) == "Authorization")
    proxy = match(r"(?:^|[; ])proxy-ep=proxy\.([a-z0-9.-]+\.githubcopilot\.com)(?:;|$)", token)
    proxy === nothing ? defaultendpoint(Copilot()) : "https://api.$(only(proxy.captures))"
end
function modelcatalogue(route::Copilot, model, headers, policy)
    url = copilotendpoint(headers) * "/models"
    cachedcatalogue(() -> httpmodels(route, url, headers; policy), policy, (model.protocol, url, headers))
end
function listmodel(::Copilot, row)
    caps = row["capabilities"]
    policy = get(get(row, "policy", Dict()), "state", "")
    get(caps, "type", "") == "chat" && get(caps["supports"], "tool_calls", true) && policy != "disabled" && (get(row, "model_picker_enabled", false) || policy == "enabled")
end
function modelentry(::Copilot, row, id)
    endpoints = get(row, "supported_endpoints", ())
    wire = "/responses" in endpoints ? :responses : "/v1/messages" in endpoints ? :anthropic : :chat
    supports = row["capabilities"]["supports"]
    ModelEntry(id, modelefforts(get(supports, "reasoning_effort", nothing)), "", wire; web_search=get(supports, "web_search", nothing))
end

opencodepath(::Union{Chat,Responses}) = "/openai/v1"
opencodepath(::Anthropic) = "/anthropic/v1"
opencodepath(::Interactions) = "/google/v1beta"

apiendpoint(::OpenCode, wire, model, headers) = endpointpath(model, opencodepath(wire))
apiendpoint(::Copilot, wire, model, headers) = copilotendpoint(headers) * (wire isa Anthropic ? "/v1" : "")
apiendpoint(route, wire, model, headers) = model.endpoint

function apiheaders(::OpenCode, wire, request)
    id = hasproperty(request, :conversation_id) ? request.conversation_id : nothing
    affinity = id === nothing ? () : ("x-opencode-session" => string(id),)
    (request.headers..., affinity...)
end
function apiheaders(::Copilot, wire, request)
    initiator = last(request.history) isa UserMessage ? "user" : "agent"
    (request.headers..., "X-Initiator" => initiator, "OpenAI-Intent" => "conversation-edits")
end
apiheaders(route, wire, request) = request.headers

wireprotocol(route, model, headers) = Val(account(route).wire)
function wireprotocol(route::Union{OpenCode,Copilot}, model, headers)
    catalogue = modelcatalogue(route, model, headers, ModelCachePolicy())
    Val(only(entry.wire for entry in catalogue.entries if entry.id == model.model))
end

provider(route::Union{Chat,Responses,Anthropic,Gemini}, request, emit) = streamreply(route, request, emit, requesturl(request.model), request.headers)
function provider(route, request, emit)
    model = request.model
    wire = wireprotocol(route, model, request.headers)
    endpoint = apiendpoint(route, wire, model, request.headers)
    headers = apiheaders(route, wire, request)
    version = wire isa Anthropic ? ("anthropic-version" => "2023-06-01",) : ()
    url = requesturl(wire, Model(; model=model.model, protocol=model.protocol, endpoint))
    streamreply(wire, request, emit, url, (headers..., version...))
end
