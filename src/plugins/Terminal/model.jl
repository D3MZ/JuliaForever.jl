struct ModelsLoading end

const ModelCatalogues = Dict{ModelRoute,Union{ModelsLoading,ModelCatalogue}}

struct ModelLookup
    route::ModelRoute
    catalogue::ModelCatalogue
end

struct ModelCommand
    chat::Symbol
    status::String
end

initialchoice(kind::ModelSelection) = kind.current

caption(kind::ModelSelection) = first(kind.route) === :none ? modellabel(kind.slot) : "$(modellabel(kind.slot)) · $(providerlabel(Val(first(kind.route))))"
emptychoices(::ModelSelection) = "Type a model ID to use it directly."

modelids(::Union{Nothing,ModelsLoading}) = String[]
modelstatus(::ModelsLoading) = "Loading models…"
modelstatus(::ModelCatalogue) = ""
modelcaption(id) = isempty(id) ? "Off" : id

function choices(kind::ModelSelection, source, query)
    needle = lowercase(query)
    items = [ListItem(id, RESET; prefix=(id == kind.current ? "✓ " : "  ") * (isempty(id) ? "Off" : "")) for id in source if occursin(needle, lowercase(modelcaption(id)))]
    ismodelid(query) && query ∉ source && !(kind.slot === :fast && needle == "off") && push!(items, ListItem(query, RESET; prefix="Use "))
    items
end

loadmodels!(model) = loadmodels!(model, agenthost(model.submit))
loadmodels!(model, ::Nothing) = ModelCatalogue()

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

function pickmodel!(model, slot, menu=nothing)
    settings = terminalsettings(model.submit)
    if settings !== nothing && needslogin(settings)
        signin!(model, Val(:login))
    elseif menu === nothing
        picker!(model, modelpicker(model, slot))
    else
        menu.kind.editor = modelpicker(model, slot)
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
        picker.message = ""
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

savemodel!(model, kind, id) = savemodel!(model, kind, id, agenthost(model.submit))
savemodel!(model, kind, id, host::Host) = selectmodel!(host, kind.slot, id, get(model.catalogues, kind.route, nothing))
function savemodel!(model, kind, id, ::Nothing)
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
            ModelCommand(chat, submit(host, chat, action, argument))
        end
    end
end

function choose!(model, picker::ChoicePicker{ModelSelection}, id::String)
    status = savemodel!(model, picker.kind, id)
    picker!(model, nothing)
    attach!(model, status)
end
