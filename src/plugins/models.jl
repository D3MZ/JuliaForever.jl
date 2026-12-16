struct ModelEntry
    id::String
    efforts::Union{Nothing,Vector{String}}
    default::String
end

ModelEntry(id) = ModelEntry(id, nothing, "")

struct ModelCatalogue
    entries::Vector{ModelEntry}
    message::String
    updated::typeof(time())
end

ModelCatalogue(entries::Vector{ModelEntry}, message="") = ModelCatalogue(entries, message, time())
ModelCatalogue(message::String) = ModelCatalogue(ModelEntry[], message)

@settings ModelCachePolicy model_catalogue(refresh_seconds, retry_seconds, connect_timeout_seconds, request_timeout_seconds)

catalogueconfig(options::NamedTuple) = catalogueconfig(ModelCachePolicy(; options...))
function catalogueconfig(policy::ModelCachePolicy)
    min(policy.refresh_seconds, policy.retry_seconds, policy.connect_timeout_seconds, policy.request_timeout_seconds) >= 0 ||
        throw(ArgumentError("Model catalogue intervals and timeouts must be nonnegative seconds."))
    policy
end

cataloguepolicy(settings) = catalogueconfig(get(settings, :model_catalogue, DEFAULTS.model_catalogue))
iscurrent(::Nothing, policy) = false
function iscurrent(catalogue::ModelCatalogue, policy)
    !iszero(policy.refresh_seconds) && catalogue.updated <= time() < expires(policy, catalogue.updated, isempty(catalogue.message))
end

modelslot(settings, ::Val{:model}) = settings.model
modelslot(settings, ::Val{:fast}) = fastsettings(settings)

function modelentry(catalogue::ModelCatalogue, id::AbstractString)
    index = findfirst(entry -> entry.id == id, catalogue.entries)
    index === nothing ? ModelEntry(id) : catalogue.entries[index]
end
modelentry(::Nothing, id::AbstractString) = ModelEntry(id)

modellabel(slot) = slot === :fast ? "Fast model" : "Model"
thinkingcaption(value) = isempty(value) ? "Default" : value
thinkinglevels(entry::ModelEntry) = [""; something(entry.efforts, String[])]

const ModelRoute = Tuple{Symbol,String}

struct ModelSelection
    slot::Symbol
    route::ModelRoute
    current::String
    other::String
end

modelroute(::Nothing) = (:none, "")
modelroute(settings) = (settings.model.protocol, settings.model.endpoint)
othermodel(settings, ::Val{:model}) = fastsettings(settings).model
othermodel(settings, ::Val{:fast}) = settings.model.model

modelselection(::Nothing, slot) = ModelSelection(slot, modelroute(nothing), "", "")
modelselection(settings, slot) = ModelSelection(slot, modelroute(settings), modelslot(settings, Val(slot)).model, othermodel(settings, Val(slot)))

providerlabel(::Val{:chatgpt}) = "ChatGPT"
providerlabel(::Val{:codex}) = "Codex"
providerlabel(::Val{:openai}) = "OpenAI"
providerlabel(::Val{:openrouter}) = "OpenRouter"
providerlabel(::Val{P}) where P = uppercasefirst(string(P))

modelids(catalogue::ModelCatalogue) = [entry.id for entry in catalogue.entries]
modellist(kind, catalogue) = unique!([kind.slot === :fast ? [""] : String[]; filter(ismodelid, [kind.current; modelids(catalogue); kind.other])])

function selecteffort(entry::ModelEntry, argument, current)
    levels = something(entry.efforts, ())
    argument == "--default" && return ""
    argument in levels && argument != "--next" && return String(argument)
    argument == "default" && return ""
    if argument in ("next", "--next")
        isempty(levels) && return nothing
        choices = thinkinglevels(entry)
        previous = something(findfirst(==(current), choices), 0)
        return choices[mod1(previous + 1, length(choices))]
    end
    entry.efforts === nothing && ismodelid(argument) ? String(argument) : nothing
end

efforthelp(entry::ModelEntry) = efforthelp(entry.id, entry.efforts)
efforthelp(id, ::Nothing) = "$id does not advertise thinking levels. Enter an explicit value or --default."
efforthelp(id, levels) = isempty(levels) ? "$id does not support a thinking effort." : "$id: $(join(levels, ", ")) · --default · --next"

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

modelefforts(values, extract=identity) = nothing
modelefforts(values::Union{AbstractVector,Tuple}, extract=identity) = unique!(String[level for value in values for level in (extract(value),) if ismodelid(level)])
advertisedeffort(value) = ismodelid(value) ? String(value) : ""

function modelentry(::OpenRouter, row, id)
    reasoning = get(row, "reasoning", nothing)
    if reasoning isa AbstractDict
        return ModelEntry(id, modelefforts(get(reasoning, "supported_efforts", nothing)), advertisedeffort(get(reasoning, "default_effort", nothing)))
    end
    parameters = get(row, "supported_parameters", nothing)
    absent = parameters isa AbstractVector && !any(in(parameters), ("reasoning", "reasoning_effort"))
    ModelEntry(id, absent ? String[] : nothing, "")
end

function modelentry(::Anthropic, row, id)
    capabilities = get(row, "capabilities", nothing)
    effort = capabilities isa AbstractDict ? get(capabilities, "effort", nothing) : nothing
    effort isa AbstractDict || return ModelEntry(id)
    levels = String[level for (level, flag) in effort if flag isa AbstractDict && get(flag, "supported", false) === true && ismodelid(level)]
    ModelEntry(id, get(effort, "supported", true) === true ? levels : String[], "")
end

function httpmodels(protocol, url, headers; policy=ModelCachePolicy(), get=HTTP.get)
    entries = ModelEntry[]
    queries, message = ((;),), ""
    while !isempty(queries) && isempty(message)
        response = get(url; headers=collect(headers), query=only(queries), cookies=false, retry=false, redirect=false, status_exception=false,
            connect_timeout=policy.connect_timeout_seconds, request_timeout=policy.request_timeout_seconds)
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

function loadcatalogue(load)
    try
        load()
    catch error
        modelcatalogueerror(error)
    end
end

modelcatalogueerror(::KeyError) = ModelCatalogue("Model list unavailable. Check the provider credential and endpoint.")
modelcatalogueerror(::Union{HTTP.HTTPError,JSON.ParseError,ArgumentError,Base.IOError,SystemError}) = ModelCatalogue("Could not load models.")
modelcatalogueerror(error) = throw(error)

function readcatalogue(path)
    readcache(path) do saved
        entries = ModelEntry[ModelEntry(row["id"], modelefforts(row["efforts"]), row["default"]) for row in saved["entries"]]
        ModelCatalogue(entries, saved["message"], saved["updated"])
    end
end

function refreshcatalogue(load, previous, path)
    fresh = loadcatalogue(load)
    if !isempty(fresh.message) && previous !== nothing && !isempty(previous.entries)
        fresh = ModelCatalogue(previous.entries, fresh.message * " Showing cached models.")
    end
    writecache(path, fresh)
    fresh
end

function cachedcatalogue(load, policy, scope)
    iszero(policy.refresh_seconds) && return loadcatalogue(load)
    path = joinpath(cachepath("model-catalogues-v1"), bytes2hex(sha256(JSON.json(scope))) * ".json")
    previous = readcatalogue(path)
    iscurrent(previous, policy) && return previous
    mkpath(dirname(path); mode=0o700)
    mkpidlock(path * ".lock"; stale_age=max(policy.retry_seconds, policy.request_timeout_seconds)) do
        latest = readcatalogue(path)
        iscurrent(latest, policy) ? latest : refreshcatalogue(load, latest, path)
    end
end

function modelcatalogue(protocol, agent)
    headers = collect(agent.plugins.authentication(agent.settings.authentication))
    url = endpointpath(agent.settings.model, "/models")
    policy = cataloguepolicy(agent.settings)
    cachedcatalogue(() -> httpmodels(protocol, url, headers; policy), policy, (agent.settings.model.protocol, url, sort(headers; by=first)))
end

modelcatalogue(agent) = loadcatalogue(() -> modelcatalogue(Val(agent.settings.model.protocol), agent))
