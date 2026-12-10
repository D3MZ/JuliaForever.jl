Base.@kwdef struct Authentication
    protocol::Symbol = Symbol(DEFAULTS.model.protocol)
    environment::String = credentialname(Val(protocol))
    token::Union{Nothing,String} = nothing
end

credential(::Nothing, environment) = ENV[environment]
credential(token::String, environment) = token
authheaders(authentication::Authentication) = authheaders(Val(authentication.protocol), authentication)
authheaders(::Val{:none}, authentication::Authentication) = ()
authheaders(protocol, authentication::Authentication) = authheaders(protocol, credential(authentication.token, authentication.environment))
authheaders(::Union{Val{:chat},Val{:responses},Val{:openai},Val{:openrouter}}, token::String) = bearerheaders(token)
bearerheaders(token) = ("Authorization" => "Bearer $token",)
authheaders(::Val{:anthropic}, token::String) = ("x-api-key" => token, "anthropic-version" => "2023-06-01")
authheaders(::Val{:gemini}, token::String) = ("x-goog-api-key" => token,)

builtin!(:authentication, _ -> authheaders; name="Authentication", description="Supply credentials to the selected provider.", category="Core")
