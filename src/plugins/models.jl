struct ModelEntry
    id::String
    efforts::Union{Nothing,Vector{String}}
    default::String
end

ModelEntry(id) = ModelEntry(id, nothing, "off")

struct ModelCatalogue
    entries::Vector{ModelEntry}
    message::String
end

ModelCatalogue(message::String) = ModelCatalogue(ModelEntry[], message)

ismodelid(id::AbstractString) = !isempty(id) && all(c -> isprint(c) && !isspace(c), id)
ismodelid(id) = false

modelentries(protocol, page) = get(page, "data", nothing)
nextmodelpage(protocol, page) = nothing
nextmodelpage(::Val{:anthropic}, page) = get(page, "has_more", false) ? (; after_id=page["last_id"]) : nothing
nextmodelpage(::Val{:gemini}, page) = haskey(page, "nextPageToken") ? (; pageToken=page["nextPageToken"]) : nothing
modelentries(::Val{:gemini}, page) = get(page, "models", nothing)

modelid(protocol, row) = get(row, "id", nothing)
modelid(::Val{:gemini}, row) = replace(get(row, "name", ""), r"^models/" => "")
modelentry(protocol, row, id) = ModelEntry(id)
listmodel(protocol, row) = true
listmodel(::Val{:gemini}, row) = "generateContent" in get(row, "supportedGenerationMethods", ())

function httpmodels(protocol, url, headers)
    entries = ModelEntry[]
    query = (;)
    while query !== nothing
        response = HTTP.get(url; headers=collect(headers), query, retry=false, redirect=false, status_exception=false, connect_timeout=5, request_timeout=15)
        response.status == 200 || return ModelCatalogue(entries, "Model list unavailable (HTTP $(response.status)).")
        page = JSON.parse(response.body)
        rows = page isa AbstractDict ? modelentries(protocol, page) : nothing
        rows isa AbstractVector || return ModelCatalogue(entries, "The provider did not return a model list.")
        for row in rows
            if row isa AbstractDict && listmodel(protocol, row)
                id = modelid(protocol, row)
                ismodelid(id) && push!(entries, modelentry(protocol, row, id))
            end
        end
        query = nextmodelpage(protocol, page)
    end
    ModelCatalogue(unique!(entry -> entry.id, entries), isempty(entries) ? "No models advertised by the provider." : "")
end

function modelcatalogue(protocol, agent)
    headers = agent.plugins.authentication(agent.settings.authentication)
    httpmodels(protocol, rstrip(agent.settings.model.endpoint, '/') * "/models", headers)
end

function modelcatalogue(agent)
    try
        modelcatalogue(Val(agent.settings.model.protocol), agent)
    catch error
        error isa Union{ChatGPTAuthError,CodexError} && return ModelCatalogue(error.message)
        error isa KeyError && return ModelCatalogue("Model list unavailable. Check the provider credential and endpoint.")
        error isa Union{HTTP.HTTPError,JSON.ParseError,ArgumentError,Base.IOError,SystemError} || rethrow()
        ModelCatalogue("Could not load models. Reopen to retry.")
    end
end

function modelefforts(row, field, key)
    entries = get(row, field, nothing)
    entries isa AbstractVector ? String[level[key] for level in entries if level isa AbstractDict && ismodelid(get(level, key, nothing))] : nothing
end
