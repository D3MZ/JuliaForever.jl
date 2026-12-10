const ModelRoute = Tuple{Symbol,String}
const ModelCatalogues = Dict{ModelRoute,Union{Nothing,ModelCatalogue}}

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
modellabel(slot) = slot === :fast ? "Fast model" : "Model"
caption(kind::ModelSelection) = first(kind.route) === :none ? modellabel(kind.slot) : "$(modellabel(kind.slot)) · $(providerlabel(Val(first(kind.route))))"
emptychoices(::ModelSelection) = "Type a model ID to use it directly."

modelids(::Nothing) = String[]
modelids(catalogue::ModelCatalogue) = [entry.id for entry in catalogue.entries]
modellist(kind, catalogue) = unique!([kind.slot === :fast ? [""] : String[]; filter(ismodelid, [kind.current; modelids(catalogue); kind.other])])
modelstatus(::Nothing) = "Loading models…"
modelstatus(catalogue::ModelCatalogue) = isempty(catalogue.entries) && isempty(catalogue.message) ? "No advertised models" : catalogue.message
modelcaption(id) = isempty(id) ? "Off" : id

function choices(kind::ModelSelection, source, query)
    needle = lowercase(query)
    items = [Tachikoma.ListItem(id, Tachikoma.RESET; prefix=(id == kind.current ? "✓ " : "  ") * (isempty(id) ? "Off" : "")) for id in source if occursin(needle, lowercase(modelcaption(id)))]
    ismodelid(query) && query ∉ source && !(kind.slot === :fast && needle == "off") && push!(items, Tachikoma.ListItem(query, Tachikoma.RESET; prefix="Use "))
    items
end

function loadmodels!(model)
    host = agenthost(model.submit)
    host === nothing && return ModelCatalogue("")
    agent = hoststate(host).agent
    route = modelroute(agent.settings)
    previous = get(model.catalogues, route, nothing)
    if previous !== nothing && !iscurrent(previous, cataloguepolicy(agent.settings))
        delete!(model.catalogues, route)
    end
    current = get!(model.catalogues, route) do
        Tachikoma.spawn_task!(model.activity.jobs, :models) do
            ModelLookup(route, modelcatalogue(agent))
        end
        nothing
    end
    current === nothing ? previous : current
end

function modelpicker(model, slot=:model)
    kind = modelselection(terminalsettings(model.submit), slot)
    catalogue = loadmodels!(model)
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

function selectedmodel(model, slot)
    settings = terminalsettings(model.submit)
    catalogue = get(model.catalogues, modelroute(settings), nothing)
    modelentry(catalogue, modelslot(settings, Val(slot)).model)
end

function savemodel!(model, kind, id)
    host = agenthost(model.submit)
    host === nothing || return selectmodel!(host, kind.slot, id, get(model.catalogues, kind.route, nothing))
    command = kind.slot === :fast ? :fastmodel : :model
    argument = isempty(id) ? "off" : id
    terminalsubmit(model.submit, model, Val(command), argument, "/$command $argument")
end

function queuemodel!(model, action, argument, draft)
    host = agenthost(model.submit)
    host === nothing && return attach!(model, terminalsubmit(model.submit, model, action, argument, draft))
    chat = model.selected
    Tachikoma.spawn_task!(model.activity.jobs, :model_command) do
        ModelCommand(chat, Base.invokelatest(dispatchcommand, host, chat, action, argument))
    end
end

function choose!(model, picker::ChoicePicker{ModelSelection}, id::String)
    status = savemodel!(model, picker.kind, id)
    picker!(model, nothing)
    attach!(model, status)
end
