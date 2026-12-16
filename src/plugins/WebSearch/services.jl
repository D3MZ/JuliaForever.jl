@kwdef struct WebQuery <: Arguments
    query::String
end

searchtool(role, name) = capabilities(Capability(role, role, "Search the web with $name. Returns source links and excerpts.", WebQuery; execution=ParallelTools()))
componenttools(::Type{WebSearch}) = searchtool(:web_search, "the connected plan")

struct SearchService{P,S}
    provider::P
    service::S
    key::Access
end

function searchplugin(id, service)
    role = Symbol(id, :_search)
    create(options) = SearchService(Val(id), service, Access(options.env[service.environment], Dict{String,String}()))
    Plugin(role, create; name="$(service.name) search", category="Tools", description="", dependencies=(:web_search,), tools=searchtool(role, service.name))
end

function searchservices(services, env)
    entries = (searchplugin(id, service) for (id, service) in pairs(services) if !isempty(get(env, service.environment, "")))
    (; (entry.role => entry for entry in entries)...)
end

searchheaders(provider, key) = bearerheaders(key.token)
searchheaders(::Val{:brave}, key) = ("X-Subscription-Token" => key.token,)

function (index::SearchService)(request::ToolRequest{WebQuery})
    search(index.service, searchheaders(index.provider, index.key), request.arguments.query, request.run.agent.settings.responses)
end

function searchpost(service, headers, body, settings)
    HTTP.post(service.endpoint; headers=["Content-Type" => "application/json", headers...], body=JSON.json(body),
        cookies=false, redirect=false, retry=false, connect_timeout=settings.connect_timeout_seconds, read_idle_timeout=settings.read_idle_timeout_seconds, request_timeout=settings.request_timeout_seconds)
end

function search(service, headers, query, settings)
    body = (; get(service, :parameters, (;))..., Symbol(service.query) => query)
    response = searchpost(service, headers, body, settings)
    hits = foldl(getindex, service.results; init=JSON.parse(response.body))
    String[excerpt(hit) for hit in hits]
end

function excerpt(hit::AbstractDict)
    fields = ("title", "url", "link", "description", "snippet", "content")
    lines = (hit[key] for key in fields if haskey(hit, key) && hit[key] isa AbstractString)
    join(Iterators.flatten((lines, get(hit, "highlights", ()))), '\n')
end
