const ModelRoute = Tuple{Symbol,String}
const ModelCatalogues = Dict{ModelRoute,Union{Nothing,ModelCatalogue}}

struct ModelLookup
    route::ModelRoute
    catalogue::ModelCatalogue
end

struct ModelSelection
    slot::Symbol
    route::ModelRoute
    current::String
    other::String
end

modelroute(::Nothing) = (:none, "")
modelroute(settings) = (settings.model.protocol, settings.model.endpoint)
modelslot(settings, ::Val{:model}) = settings.model
modelslot(settings, ::Val{:fast}) = fastsettings(settings)
othermodel(settings, ::Val{:model}) = fastsettings(settings).model
othermodel(settings, ::Val{:fast}) = settings.model.model

modelselection(::Nothing, slot) = ModelSelection(slot, modelroute(nothing), "", "")
modelselection(settings, slot) = ModelSelection(slot, modelroute(settings), modelslot(settings, Val(slot)).model, othermodel(settings, Val(slot)))
initialchoice(kind::ModelSelection) = kind.current

providerlabel(::ChatGPT) = "ChatGPT"
providerlabel(::Codex) = "Codex"
providerlabel(::Val{:openai}) = "OpenAI"
providerlabel(::Val{:openrouter}) = "OpenRouter"
providerlabel(::Val{P}) where P = uppercasefirst(string(P))
modellabel(slot) = slot === :fast ? "Fast model" : "Model"
caption(kind::ModelSelection) = first(kind.route) === :none ? modellabel(kind.slot) : "$(modellabel(kind.slot)) · $(providerlabel(Val(first(kind.route))))"
emptychoices(::ModelSelection) = "Type a model ID to use it directly."

modelids(::Nothing) = String[]
modelids(catalogue::ModelCatalogue) = [entry.id for entry in catalogue.entries]
modellist(kind, catalogue) = unique!([kind.slot === :fast ? [""] : String[]; filter(ismodelid, [kind.current; modelids(catalogue); kind.other])])
modelstatus(::Nothing) = "Loading models…"
modelstatus(catalogue::ModelCatalogue) = catalogue.message
modelcaption(id) = isempty(id) ? "Off" : id

function choices(kind::ModelSelection, source, query)
    needle = lowercase(query)
    items = [Tachikoma.ListItem(id, Tachikoma.RESET; prefix=(id == kind.current ? "✓ " : "  ") * (isempty(id) ? "Off" : "")) for id in source if occursin(needle, lowercase(modelcaption(id)))]
    ismodelid(query) && query ∉ source && !(kind.slot === :fast && needle == "off") && push!(items, Tachikoma.ListItem(query, Tachikoma.RESET; prefix="Use "))
    items
end

function loadmodels!(model; retry=false)
    host = agenthost(model.submit)
    host === nothing && return ModelCatalogue("")
    agent = hoststate(host).agent
    route = modelroute(agent.settings)
    failure = get(model.catalogues, route, nothing)
    retry && failure !== nothing && !isempty(failure.message) && delete!(model.catalogues, route)
    get!(model.catalogues, route) do
        Tachikoma.spawn_task!(model.activity.jobs, :models) do
            ModelLookup(route, modelcatalogue(agent))
        end
        nothing
    end
end

function modelpicker(model, slot=:model)
    kind = modelselection(terminalsettings(model.submit), slot)
    catalogue = loadmodels!(model; retry=true)
    ChoicePicker(kind, modellist(kind, catalogue); message=modelstatus(catalogue))
end

function acceptmodels!(model, picker::ChoicePicker{ModelSelection}, lookup)
    picker.kind.route == lookup.route || return
    selected = selectedchoice(picker)
    picker.source = modellist(picker.kind, lookup.catalogue)
    picker.width = choicewidth(picker.source)
    picker.message = modelstatus(lookup.catalogue)
    filterchoices!(picker; selected, offset=picker.list.offset)
end
acceptmodels!(model, picker, lookup) = nothing
thinkinglevels(entry::ModelEntry) = entry.efforts === nothing ? collect(THINKING_LEVELS) : union(["off"], entry.efforts)

function modelentry(catalogue::ModelCatalogue, id::AbstractString)
    index = findfirst(entry -> entry.id == id, catalogue.entries)
    index === nothing ? ModelEntry(id) : catalogue.entries[index]
end
modelentry(::Nothing, id::AbstractString) = ModelEntry(id)

function selectedmodel(model, slot)
    settings = terminalsettings(model.submit)
    catalog = get(model.catalogues, modelroute(settings), nothing)
    id = modelslot(settings, Val(slot)).model
    modelentry(catalog, responsemodel(Val(settings.model.protocol), id))
end

function modelpatch(model, kind, id)
    settings = terminalsettings(model.submit)
    previous = modelslot(settings, Val(kind.slot)).thinking
    catalogue = get(model.catalogues, kind.route, nothing)
    entry = modelentry(catalogue, responsemodel(Val(first(kind.route)), id))
    thinking = entry.efforts === nothing || previous == "off" || previous in entry.efforts ? previous : entry.default
    (; kind.slot => (thinking == previous ? (model=id,) : (model=id, thinking=thinking)))
end

function savemodel!(model, kind, id)
    command = kind.slot === :fast ? :fastmodel : :model
    fallback = isempty(id) ? "off" : id
    status = "$(modellabel(kind.slot)): $(modelcaption(id))"
    host = agenthost(model.submit)
    host === nothing ? terminalsubmit(model.submit, model, Val(command), fallback, "/$command $fallback") : setpreferences!(host, modelpatch(model, kind, id), status)
end

function choose!(model, picker::ChoicePicker{ModelSelection}, id::String)
    status = savemodel!(model, picker.kind, id)
    picker!(model, nothing)
    attach!(model, status)
end
