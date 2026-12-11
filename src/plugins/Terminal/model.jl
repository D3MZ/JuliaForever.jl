struct ModelsLoading end

const ModelRoute = Tuple{Symbol,String}
const ModelCatalogues = Dict{ModelRoute,Union{ModelsLoading,ModelCatalogue}}

struct ModelLookup
    route::ModelRoute
    catalogue::ModelCatalogue
end

struct ModelCommand
    chat::Symbol
    status::String
end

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
initialchoice(kind::ModelSelection) = kind.current

providerlabel(::ChatGPT) = "ChatGPT"
providerlabel(::Codex) = "Codex"
providerlabel(::Val{:openai}) = "OpenAI"
providerlabel(::Val{:openrouter}) = "OpenRouter"
providerlabel(::Val{P}) where P = uppercasefirst(string(P))
caption(kind::ModelSelection) = first(kind.route) === :none ? modellabel(kind.slot) : "$(modellabel(kind.slot)) · $(providerlabel(Val(first(kind.route))))"
emptychoices(::ModelSelection) = "Type a model ID to use it directly."

modelids(::Union{Nothing,ModelsLoading}) = String[]
modelids(catalogue::ModelCatalogue) = [entry.id for entry in catalogue.entries]
modellist(kind, catalogue) = unique!([kind.slot === :fast ? [""] : String[]; filter(ismodelid, [kind.current; modelids(catalogue); kind.other])])
modelstatus(::ModelsLoading) = "Loading models…"
modelstatus(catalogue::ModelCatalogue) = catalogue.message
modelcaption(id) = isempty(id) ? "Off" : id

function choices(kind::ModelSelection, source, query)
    needle = lowercase(query)
    items = [ListItem(id, RESET; prefix=(id == kind.current ? "✓ " : "  ") * (isempty(id) ? "Off" : "")) for id in source if occursin(needle, lowercase(modelcaption(id)))]
    ismodelid(query) && query ∉ source && !(kind.slot === :fast && needle == "off") && push!(items, ListItem(query, RESET; prefix="Use "))
    items
end

loadmodels!(model) = loadmodels!(model, agenthost(model.submit))
loadmodels!(model, ::Nothing) = ModelCatalogue("")

function loadmodels!(model, host)
    agent = hoststate(host).agent
    route = modelroute(agent.settings)
    cached = get(model.catalogues, route, nothing)
    if cached isa ModelCatalogue && !iscurrent(cached, cataloguepolicy(agent.settings))
        delete!(model.catalogues, route)
    end
    get!(model.catalogues, route) do
        spawn_task!(model.activity.jobs, :models) do
            ModelLookup(route, modelcatalogue(agent))
        end
        ModelsLoading()
    end
end

function modelpicker(model, slot=:model)
    kind = modelselection(terminalsettings(model.submit), slot)
    catalogue = loadmodels!(model)
    ChoicePicker(kind, modellist(kind, catalogue); message=modelstatus(catalogue))
end

function acceptmodels!(model, picker::ChoicePicker{ModelSelection}, lookup)
    if picker.kind.route == lookup.route
        choice = selected(picker)
        picker.source = modellist(picker.kind, lookup.catalogue)
        picker.width = choicewidth(picker.source)
        picker.message = modelstatus(lookup.catalogue)
        filterchoices!(picker; selected=choice, offset=picker.list.offset)
    end
    picker
end
acceptmodels!(model, picker, lookup) = model
modelentry(::ModelsLoading, id::AbstractString) = ModelEntry(id)

function selectedmodel(model, slot)
    settings = terminalsettings(model.submit)
    catalog = get(model.catalogues, modelroute(settings), nothing)
    id = modelslot(settings, Val(slot)).model
    modelentry(catalog, id)
end

function savemodel!(model, kind, id)
    host = agenthost(model.submit)
    host === nothing || return selectmodel!(host, kind.slot, id, get(model.catalogues, kind.route, nothing))
    command = kind.slot === :fast ? :fastmodel : :model
    argument = isempty(id) ? "off" : id
    submit(model.submit, model, Val(command), argument, "/$command $argument")
end

function queuemodel!(model, action, argument, draft)
    host = agenthost(model.submit)
    if host === nothing
        attach!(model, submit(model.submit, model, action, argument, draft))
    else
        chat = model.selected
        spawn_task!(model.activity.jobs, :model_command) do
            ModelCommand(chat, invokelatest(dispatchcommand, host, chat, action, argument))
        end
    end
end

function choose!(model, picker::ChoicePicker{ModelSelection}, id::String)
    status = savemodel!(model, picker.kind, id)
    picker!(model, nothing)
    attach!(model, status)
end
