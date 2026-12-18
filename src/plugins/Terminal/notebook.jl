NotebookClient(::Nothing) = NotebookClient(Notebook(), nothing, DEFAULTS.web)
function NotebookClient(host::Host)
    agent = hoststate(host).agent
    NotebookClient(agent.plugins.notebook, agent.journal, agent.settings.web)
end

function entries(model, ::Nothing, edits)
    rows = NotebookEntry[]
    for slot in slots(model.views[model.selected])
        entries!(rows, model.views[slot].source)
    end
    rows
end

function entries(model, host::Host, edits)
    state = hoststate(host)
    root = model.views[model.selected]
    rows = entries!(NotebookEntry[], root.source)
    for id in root.turns
        message = model.views[id].source
        entries!(rows, message)
        foreach(thread -> entries!(rows, thread), threads(state, message))
    end
    anchors!(rows, state, edits)
end

# Edits can cross a page boundary. Resolve their original journal addresses,
# including erased letters, without replaying every preceding message.
function anchors!(rows, state, edits)
    anchors = Set{String}()
    for edit in edits, id in Iterators.flatten(((edit.after,), edit.erase))
        startswith(id, "message-") && push!(anchors, first(rsplit(id, ':'; limit=2)))
    end
    setdiff!(anchors, (entry.id for entry in rows))
    ids = unique(Symbol(first(rsplit(chopprefix(key, "message-"), '-'; limit=2))) for key in anchors)
    for id in ids
        entries = entries!(NotebookEntry[], threadhistory(state, id))
        append!(rows, (entry for entry in entries if entry.id in anchors))
    end
    rows
end

function indices(chat, key)
    if key === :home
        1:chat.total
    elseif key === :current
        first(chat.window):chat.total
    elseif key === :pageup
        first(chat.window)-1:-1:1
    elseif key === :pagedown
        last(chat.window)+1:chat.total
    else
        chat.total:-1:1
    end
end

function visualrows(entry::NotebookEntry, width)
    sum(max(1, cld(textwidth(line), width)) for line in eachsplit(entry.text, '\n'))
end

window!(model, ::Nothing, key) = model
function window!(model, host::Host, key)
    state = hoststate(host)
    source = state.sessions[model.selected]
    root = project!(model.views, source)
    ids = collect(Symbol, messageids(source))
    chat = model.chat
    chat.total = length(ids)
    order = indices(chat, key)
    width, height = model.performance.size
    remaining = max(1, height - 2)
    empty!(root.turns)
    for i in Iterators.takewhile(_ -> remaining > 0, order)
        id = ids[i]
        view = get!(() -> conversationview(threadhistory(state, id); chat=source.id, status="Complete"), model.views, id)
        push!(root.turns, id)
        rows = entries!(NotebookEntry[], view.source)
        remaining -= sum(entry -> visualrows(entry, max(1, width - 2)), rows; init=1)
    end
    Base.step(order) < 0 && reverse!(root.turns)
    start = Base.step(order) < 0 ? first(order) - length(root.turns) + 1 : first(order)
    chat.window = start:start+length(root.turns)-1
    model
end

writer(model) = model.client.writers[model.selected]
function openpage!(model, key=:end_key)
    host = agenthost(model.submit)
    writer!(model.client, model.selected) do edits
        window!(model, host, key)
        entries(model, host, edits)
    end
end

function releasepage!(model)
    client = model.client
    if !isnothing(client.journal)
        delete!(client.writers, model.selected)
        filter!(model.views) do (_, view)
            view.chat !== model.selected || !isempty(view.pending) || view.running > 0
        end
        empty!(model.transcript.thumbnails)
        empty!(model.activity.replies)
        empty!(model.transcript)
    end
    model
end

function reopen!(model, key)
    previous = writer(model)
    releasepage!(model)
    author = openpage!(model, key)
    append!(author.undo, previous.undo)
    append!(author.redo, previous.redo)
    author
end

function turnpage!(model, key)
    chat = model.chat
    earlier = key in (:pageup, :home) && first(chat.window) > 1
    later = key in (:pagedown, :end_key) && last(chat.window) < chat.total
    if earlier || later
        publish!(model)
        author = reopen!(model, key)
        key in (:home, :pagedown) && point!(author, anchored(author.page, 1, 0))
        reset!(model.pointer)
    end
    earlier || later
end

function turnpage!(model, pane, event)
    upper = event.button === Tachikoma.mouse_scroll_up && iszero(pane.offset)
    lower = event.button === Tachikoma.mouse_scroll_down && pane.offset + pane.last_area.height >= length(model.transcript.paper.lines)
    upper && turnpage!(model, :pageup) || lower && turnpage!(model, :pagedown)
end

publish!(model::Terminal) = publish!(model.client, writer(model), agenthost(model.submit))
function sync!(model::Terminal)
    publish!(model)
    author = writer(model)
    chat = model.chat
    turns = model.views[model.selected].turns
    if model.transcript.refresh && !isnothing(model.client.journal) && length(turns) > length(chat.window)
        state = hoststate(agenthost(model.submit))
        tail = last(chat.window) == chat.total
        chat.total = count(Returns(true), messageids(state.sessions[model.selected]))
        tail && (chat.window = first(chat.window):chat.total)
        if length(turns) > last(model.performance.size) && !isselected(author) && author.caret.row == length(author.page.rows)
            reopen!(model, tail ? :end_key : :current)
        end
    end
    sync!(model.client, writer(model), model.transcript.refresh) do edits
        entries(model, agenthost(model.submit), edits)
    end
    model.transcript.refresh = false
    model
end
