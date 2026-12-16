@kwdef struct Authentication
    protocol::Symbol = Symbol(DEFAULTS.model.protocol)
    environment::String = credentialname(Val(protocol))
    token::Union{Nothing,String} = nothing
    stored::Bool = environment == credentialname(Val(protocol))
end

Authentication(authentication::Authentication, model) = authentication
function Authentication(values::NamedTuple, model::Model)
    protocol = Symbol(get(values, :protocol, model.protocol))
    stored = protocol == model.protocol && model.endpoint == defaultendpoint(Val(protocol)) && !haskey(values, :environment)
    Authentication(; values..., protocol, stored)
end

credential(::Nothing, environment) = ENV[environment]
credential(token::String, environment) = token
authheaders(authentication::Authentication) = authheaders(Val(authentication.protocol), authentication)
authheaders(::Val{:none}, authentication::Authentication) = ()
function authheaders(protocol, authentication::Authentication)
    if authentication.token === nothing && authentication.stored && hassaved(protocol)
        authheaders(protocol, access(protocol))
    else
        authheaders(protocol, credential(authentication.token, authentication.environment))
    end
end
bearerheaders(token) = ("Authorization" => "Bearer $token",)
authheaders(::Union{Chat,Responses,OpenAI,OpenRouter}, token::String) = bearerheaders(token)
authheaders(::Anthropic, token::String) = ("x-api-key" => token, "anthropic-version" => "2023-06-01")
authheaders(::Gemini, token::String) = ("x-goog-api-key" => token,)

component(::Type{Authentication}, options) = authheaders
