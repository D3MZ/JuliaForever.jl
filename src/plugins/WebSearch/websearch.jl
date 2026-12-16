struct WebSearch <: Component end
componentname(::Type{WebSearch}) = :web_search
componenttitle(::Type{WebSearch}) = "Web search"
dependencies(::Type{WebSearch}) = (:provider, :authentication)

ishosted(agent) = haskey(agent.plugins, :web_search) && agent.settings.web_search.native && toolpolicy(CONVERSATION[], agent.settings) == "allow"
hosted(agent::Agent) = ishosted(agent) ? agent.plugins.web_search(agent) : (;)

hosted(body, request) = body
function hosted(body, request::InferenceRequest)
    extra = request.hosted
    isempty(extra) ? body : merge(body, extra, (; tools=(get(body, :tools, ())..., extra.tools...)))
end

function (::WebSearch)(agent::Agent)
    (; model, web_search) = agent.settings
    route = Val(model.protocol)
    rstrip(model.endpoint, '/') == defaultendpoint(route) ? searchtools(route, agent, web_search) : (;)
end

searchtools(route, agent, config) = (;)
searchtools(::Union{ChatGPT,Codex}, agent, config) = (tools=(config.openai,),)
searchtools(::OpenRouter, agent, config) = (tools=(config.openrouter,),)
function searchtools(::Union{Val{:xai},Val{:meta}}, agent, config)
    occursin(Regex(config.responses_models), agent.settings.model.model) ? (tools=(config.responses,),) : (;)
end
searchtools(::Ultra, agent, config) = (tools=(config.interactions,),)

function searchtools(route::Union{OpenCode,Copilot}, agent, config)
    entry = modelentry(modelcatalogue(agent), agent.settings.model.model)
    supported = route isa Copilot ? entry.web_search === true : supportssearch(Val(entry.wire), entry.id, config)
    supported && entry.wire in (:responses, :anthropic, :interactions) ? (tools=(config[entry.wire],),) : (;)
end

supportssearch(::Chat, id, config) = false
supportssearch(::Responses, id, config) = occursin(Regex(config.openai_models), id) || occursin(Regex(config.responses_models), id)
supportssearch(::Anthropic, id, config) = occursin(Regex(config.anthropic_models), id)
supportssearch(::Interactions, id, config) = occursin(Regex(config.gemini_models), id)

function searchtools(::Union{OpenAI,Responses}, agent, config)
    model = agent.settings.model
    supported = occursin(Regex(config.openai_models), model.model) && model.thinking != "minimal"
    supported ? (tools=(config.openai,),) : (;)
end
function searchtools(::Gemini, agent, config)
    supported = occursin(Regex(config.gemini_models), agent.settings.model.model)
    supported ? (tools=(config.gemini,), toolConfig=(includeServerSideToolInvocations=true,)) : (;)
end
function searchtools(::Anthropic, agent, config)
    entry = modelentry(modelcatalogue(agent), agent.settings.model.model)
    entry.web_search === true ? (tools=(config.anthropic,),) : (;)
end

include("citations.jl")
include("services.jl")
include("plans.jl")
