@kwdef struct Authentication
    protocol::Symbol = Symbol(DEFAULTS.model.protocol)
    environment::String = credentialname(Val(protocol))
    token::Union{Nothing,String} = nothing
end

Authentication(authentication::Authentication, protocol) = authentication
Authentication(values::NamedTuple, protocol) = Authentication(; values..., protocol=Symbol(get(values, :protocol, protocol)))

credential(::Nothing, environment) = ENV[environment]
credential(token::String, environment) = token
authheaders(authentication::Authentication) = authheaders(Val(authentication.protocol), authentication)
authheaders(::Val{:none}, authentication::Authentication) = ()
authheaders(protocol, authentication::Authentication) = authheaders(protocol, credential(authentication.token, authentication.environment))
bearerheaders(token) = ("Authorization" => "Bearer $token",)
authheaders(::Union{Chat,Responses,OpenAI,OpenRouter}, token::String) = bearerheaders(token)
authheaders(::Anthropic, token::String) = ("x-api-key" => token, "anthropic-version" => "2023-06-01")
authheaders(::Gemini, token::String) = ("x-goog-api-key" => token,)

component(::Type{Authentication}, options) = authheaders
