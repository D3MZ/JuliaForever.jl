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

Base.@kwdef struct ModelCachePolicy
    refresh_seconds::Int = DEFAULTS.model_catalogue.refresh_seconds
    retry_seconds::Int = DEFAULTS.model_catalogue.retry_seconds
    connect_timeout_seconds::Int = DEFAULTS.model_catalogue.connect_timeout_seconds
    request_timeout_seconds::Int = DEFAULTS.model_catalogue.request_timeout_seconds
end

catalogueconfig(options::NamedTuple) = catalogueconfig(ModelCachePolicy(; options...))
function catalogueconfig(policy::ModelCachePolicy)
    min(policy.refresh_seconds, policy.retry_seconds, policy.connect_timeout_seconds, policy.request_timeout_seconds) >= 0 ||
        throw(ArgumentError("Model catalogue intervals and timeouts must be nonnegative seconds."))
    policy
end

cataloguepolicy(settings) = catalogueconfig(get(settings, :model_catalogue, (;)))
iscurrent(::Nothing, policy) = false
function iscurrent(catalogue::ModelCatalogue, policy)
    ttl = isempty(catalogue.message) ? policy.refresh_seconds : policy.retry_seconds
    !iszero(policy.refresh_seconds) && 0 <= time() - catalogue.updated < ttl
end

modelslot(settings, ::Val{:model}) = settings.model
modelslot(settings, ::Val{:fast}) = fastsettings(settings)

function modelentry(catalogue::ModelCatalogue, id::AbstractString)
    index = findfirst(entry -> entry.id == id, catalogue.entries)
    index === nothing ? ModelEntry(id) : catalogue.entries[index]
end
modelentry(::Nothing, id::AbstractString) = ModelEntry(id)

thinkingcaption(value) = isempty(value) ? "Default" : value
thinkinglevels(entry::ModelEntry) = [""; something(entry.efforts, String[])]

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

modelefforts(values, extract=identity) = nothing
modelefforts(values::Union{AbstractVector,Tuple}, extract=identity) = unique!(String[level for value in values for level in (extract(value),) if ismodelid(level)])
advertisedeffort(value) = ismodelid(value) ? String(value) : ""

function modelentry(::Val{:openrouter}, row, id)
    reasoning = get(row, "reasoning", nothing)
    if reasoning isa AbstractDict
        return ModelEntry(id, modelefforts(get(reasoning, "supported_efforts", nothing)), advertisedeffort(get(reasoning, "default_effort", nothing)))
    end
    parameters = get(row, "supported_parameters", nothing)
    absent = parameters isa AbstractVector && !any(in(parameters), ("reasoning", "reasoning_effort"))
    ModelEntry(id, absent ? String[] : nothing, "")
end

function modelentry(::Val{:anthropic}, row, id)
    capabilities = get(row, "capabilities", nothing)
    effort = capabilities isa AbstractDict ? get(capabilities, "effort", nothing) : nothing
    effort isa AbstractDict || return ModelEntry(id)
    # The remaining capability keys are provider-named levels.
    levels = String[level for (level, flag) in effort if flag isa AbstractDict && get(flag, "supported", false) === true && ismodelid(level)]
    ModelEntry(id, get(effort, "supported", true) === true ? levels : String[], "")
end

function httpmodels(protocol, url, headers, policy)
    entries = ModelEntry[]
    query = (;)
    while query !== nothing
        response = HTTP.get(url; headers, query, cookies=false, retry=false, redirect=false, status_exception=false, connect_timeout=policy.connect_timeout_seconds, request_timeout=policy.request_timeout_seconds)
        response.status == 200 || return ModelCatalogue("Model list unavailable (HTTP $(response.status)).")
        page = JSON.parse(response.body)
        rows = page isa AbstractDict ? modelentries(protocol, page) : nothing
        rows isa AbstractVector || return ModelCatalogue("The provider did not return a model list.")
        for row in rows
            if row isa AbstractDict && listmodel(protocol, row)
                id = modelid(protocol, row)
                ismodelid(id) && push!(entries, modelentry(protocol, row, id))
            end
        end
        query = nextmodelpage(protocol, page)
    end
    ModelCatalogue(unique!(entry -> entry.id, entries))
end

function loadcatalogue(load)
    try
        load()
    catch error
        error isa Union{ChatGPTAuthError,CodexError} && return ModelCatalogue(error.message)
        error isa KeyError && return ModelCatalogue("Model list unavailable. Check the provider credential and endpoint.")
        error isa Union{HTTP.HTTPError,JSON.ParseError,ArgumentError,Base.IOError,SystemError} || rethrow()
        ModelCatalogue("Could not load models.")
    end
end

cataloguedir(env=ENV) = joinpath(get(env, "XDG_CACHE_HOME", joinpath(homedir(), ".cache")), "jf", "model-catalogues-v1")

function catalogueio(operation)
    try
        operation()
    catch error
        error isa InterruptException && rethrow()
        nothing
    end
end

function readcatalogue(path)
    isfile(path) || return nothing
    catalogueio() do
        saved = JSON.parsefile(path)
        entries = ModelEntry[ModelEntry(row["id"], modelefforts(row["efforts"]), row["default"]) for row in saved["entries"]]
        ModelCatalogue(entries, saved["message"], saved["updated"])
    end
end

function refreshcatalogue(load, previous, path)
    fresh = loadcatalogue(load)
    if !isempty(fresh.message) && previous !== nothing && !isempty(previous.entries)
        fresh = ModelCatalogue(previous.entries, fresh.message * " Showing cached models.")
    end
    catalogueio(() -> atomicwrite(io -> JSON.print(io, fresh), path))
    fresh
end

function cachedcatalogue(load, policy, scope)
    iszero(policy.refresh_seconds) && return loadcatalogue(load)
    path = joinpath(cataloguedir(), bytes2hex(sha256(JSON.json(scope))) * ".json")
    previous = readcatalogue(path)
    iscurrent(previous, policy) && return previous
    # Lock per credential and provider so a cold cache is fetched only once.
    locked = catalogueio() do
        mkpath(dirname(path); mode=0o700)
        mkpidlock(path * ".lock"; stale_age=max(policy.retry_seconds, policy.request_timeout_seconds)) do
            latest = readcatalogue(path)
            iscurrent(latest, policy) ? latest : refreshcatalogue(load, latest, path)
        end
    end
    locked === nothing ? loadcatalogue(load) : locked
end

function modelcatalogue(protocol, agent)
    headers = collect(agent.plugins.authentication(agent.settings.authentication))
    url = rstrip(agent.settings.model.endpoint, '/') * "/models"
    policy = cataloguepolicy(agent.settings)
    cachedcatalogue(() -> httpmodels(protocol, url, headers, policy), policy, (agent.settings.model.protocol, url, sort(headers; by=first)))
end

modelcatalogue(agent) = loadcatalogue(() -> modelcatalogue(Val(agent.settings.model.protocol), agent))
