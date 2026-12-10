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

modelentries(protocol, page) = get(page, "data", ())
nextmodelpage(protocol, page) = ()
nextmodelpage(::Anthropic, page) = get(page, "has_more", false) ? ((; after_id=page["last_id"]),) : ()
nextmodelpage(::Gemini, page) = haskey(page, "nextPageToken") ? ((; pageToken=page["nextPageToken"]),) : ()
modelentries(::Gemini, page) = get(page, "models", ())

modelid(protocol, row) = get(row, "id", "")
modelid(::Gemini, row) = replace(get(row, "name", ""), r"^models/" => "")
modelentry(protocol, row, id) = ModelEntry(id)
listmodel(protocol, row) = true
listmodel(::Gemini, row) = "generateContent" in get(row, "supportedGenerationMethods", ())

function httpmodels(protocol, url, headers; get=HTTP.get)
    entries = ModelEntry[]
    queries, message = ((;),), ""
    while !isempty(queries) && isempty(message)
        response = get(url; headers=collect(headers), query=only(queries), retry=false, redirect=false, status_exception=false, connect_timeout=5, request_timeout=15)
        page = modelpage(protocol, response)
        append!(entries, page.entries)
        queries, message = page.queries, page.message
    end
    unique!(entry -> entry.id, entries)
    ModelCatalogue(entries, isempty(message) && isempty(entries) ? "No models advertised by the provider." : message)
end

function modelpage(protocol, response)
    if response.status == 200
        page = JSON.parse(response.body)
        rows = page isa AbstractDict ? modelentries(protocol, page) : ()
        modelpage(protocol, page, rows)
    else
        (; entries=ModelEntry[], queries=(), message="Model list unavailable (HTTP $(response.status)).")
    end
end

modelpage(protocol, page, rows) = (; entries=ModelEntry[], queries=(), message="The provider did not return a model list.")
function modelpage(protocol, page, rows::AbstractVector)
    entries = ModelEntry[modelentry(protocol, row, modelid(protocol, row)) for row in rows if row isa AbstractDict && listmodel(protocol, row) && ismodelid(modelid(protocol, row))]
    (; entries, queries=nextmodelpage(protocol, page), message="")
end

function modelcatalogue(protocol, agent)
    headers = agent.plugins.authentication(agent.settings.authentication)
    httpmodels(protocol, rstrip(agent.settings.model.endpoint, '/') * "/models", headers)
end

function modelcatalogue(agent)
    try
        modelcatalogue(Val(agent.settings.model.protocol), agent)
    catch error
        modelcatalogueerror(error)
    end
end

function modelefforts(row, field, key)
    entries = get(row, field, nothing)
    entries isa AbstractVector ? String[level[key] for level in entries if level isa AbstractDict && ismodelid(get(level, key, nothing))] : nothing
end

modelcatalogueerror(::KeyError) = ModelCatalogue("Model list unavailable. Check the provider credential and endpoint.")
modelcatalogueerror(::Union{HTTP.HTTPError,JSON.ParseError,ArgumentError,Base.IOError,SystemError}) = ModelCatalogue("Could not load models. Reopen to retry.")
modelcatalogueerror(error) = throw(error)
