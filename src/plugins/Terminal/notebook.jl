NotebookClient(::Nothing) = NotebookClient(Notebook(), nothing, DEFAULTS.web)
function NotebookClient(host::Host)
    agent = hoststate(host).agent
    NotebookClient(agent.plugins.notebook, agent.journal, agent.settings.web)
end

function entries(model, ::Nothing)
    rows = NotebookEntry[]
    for slot in slots(model.views[model.selected])
        entries!(rows, model.views[slot].source)
    end
    rows
end

function entries(model, host::Host)
    state = hoststate(host)
    entries(state, state.sessions[model.selected])
end

writer(model) = model.client.writers[model.selected]
function openpage!(model)
    writer!(model.client, model.selected) do
        entries(model, agenthost(model.submit))
    end
end

publish!(model::Terminal) = publish!(model.client, writer(model), agenthost(model.submit))
function sync!(model::Terminal)
    publish!(model)
    sync!(model.client, writer(model), model.transcript.refresh) do
        entries(model, agenthost(model.submit))
    end
    model.transcript.refresh = false
    model
end
