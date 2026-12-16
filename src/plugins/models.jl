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

@settings ModelCachePolicy model_catalogue(refresh_seconds, connect_timeout_seconds, request_timeout_seconds)

catalogueconfig(options::NamedTuple) = ModelCachePolicy(; options...)
catalogueconfig(policy::ModelCachePolicy) = policy

cataloguepolicy(settings) = catalogueconfig(get(settings, :model_catalogue, DEFAULTS.model_catalogue))
iscurrent(::Nothing, policy) = false
function iscurrent(catalogue::ModelCatalogue, policy)
    !iszero(policy.refresh_seconds) && catalogue.updated <= time() < catalogue.updated + policy.refresh_seconds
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
    if argument == "--default"
        ""
    elseif argument != "--next" && argument in levels
        String(argument)
    elseif argument == "default"
        ""
    elseif argument in ("next", "--next")
        choices = thinkinglevels(entry)
        previous = something(findfirst(==(current), choices), 0)
        isempty(levels) ? nothing : choices[mod1(previous + 1, length(choices))]
    else
        entry.efforts === nothing && ismodelid(argument) ? String(argument) : nothing
    end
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

modelentry(protocol::OpenRouter, row, id) = modelentry(protocol, row, id, get(row, "reasoning", nothing))
modelentry(::OpenRouter, row, id, reasoning::AbstractDict) = ModelEntry(id, modelefforts(get(reasoning, "supported_efforts", nothing)), advertisedeffort(get(reasoning, "default_effort", nothing)))
function modelentry(::OpenRouter, row, id, reasoning)
    parameters = get(row, "supported_parameters", nothing)
    absent = parameters isa AbstractVector && !any(in(parameters), ("reasoning", "reasoning_effort"))
    ModelEntry(id, absent ? String[] : nothing, "")
end

function modelentry(::Anthropic, row, id)
    capabilities = get(row, "capabilities", nothing)
    effort = capabilities isa AbstractDict ? get(capabilities, "effort", nothing) : nothing
    anthropicentry(id, effort)
end

anthropicentry(id, effort) = ModelEntry(id)
function anthropicentry(id, effort::AbstractDict)
    levels = String[level for (level, flag) in effort if flag isa AbstractDict && get(flag, "supported", false) === true && ismodelid(level)]
    ModelEntry(id, get(effort, "supported", true) === true ? levels : String[], "")
end

function httpmodels(protocol, url, headers; policy=ModelCachePolicy(), get=HTTP.get)
    entries = ModelEntry[]
    queries = ((;),)
    while !isempty(queries)
        response = get(url; headers=collect(headers), query=only(queries), cookies=false, retry=false, redirect=false,
            connect_timeout=policy.connect_timeout_seconds, request_timeout=policy.request_timeout_seconds)
        page = JSON.parse(String(response.body))
        append!(entries, modelpage(protocol, page))
        queries = nextmodelpage(protocol, page)
    end
    ModelCatalogue(unique!(entry -> entry.id, entries))
end
function modelpage(protocol, page)
    ModelEntry[modelentry(protocol, row, modelid(protocol, row)) for row in modelentries(protocol, page) if listmodel(protocol, row) && ismodelid(modelid(protocol, row))]
end

function readcatalogue(path)
    readcache(path) do saved
        entries = ModelEntry[ModelEntry(row["id"], modelefforts(row["efforts"]), row["default"]) for row in saved["entries"]]
        ModelCatalogue(entries, saved["message"], saved["updated"])
    end
end

function cachedcatalogue(load, policy, scope)
    if iszero(policy.refresh_seconds)
        load()
    else
        path = joinpath(cachepath("model-catalogues-v1"), bytes2hex(sha256(JSON.json(scope))) * ".json")
        previous = readcatalogue(path)
        iscurrent(previous, policy) ? previous : refreshcatalogue(load, policy, path)
    end
end

function refreshcatalogue(load, policy, path)
    mkpath(dirname(path); mode=0o700)
    mkpidlock(path * ".lock"; stale_age=policy.request_timeout_seconds) do
        latest = readcatalogue(path)
        if iscurrent(latest, policy)
            latest
        else
            fresh = load()
            writecache(path, fresh)
            fresh
        end
    end
end

function modelcatalogue(protocol, agent)
    headers = collect(agent.plugins.authentication(agent.settings.authentication))
    url = endpointpath(agent.settings.model, "/models")
    policy = cataloguepolicy(agent.settings)
    cachedcatalogue(() -> httpmodels(protocol, url, headers; policy), policy, (agent.settings.model.protocol, url, sort(headers; by=first)))
end

modelcatalogue(agent) = modelcatalogue(Val(agent.settings.model.protocol), agent)
