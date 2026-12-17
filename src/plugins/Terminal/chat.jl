struct TerminalChat
    ids::Vector{Symbol}
    tabs::TabBar{BracketTabs}
end

chatlabel(id) = [Span(sanitize(string(id), isprint), RESET)]
chatlabel(id, ::Nothing) = chatlabel(id)
chatlabel(id, host::Host) = chatlabel(sessionlabel(id, latest(hoststate(host), id)))
TerminalChat(id::Symbol) = TerminalChat([id], TabBar([chatlabel(id)]; focused=true))
terminalowner(submit, id) = id
terminalowner(callback::HostSubmission, id) = owner(callback.x, id)
terminalids(model) = model.chat.ids

function register!(model, id)
    tabs = model.chat
    index = searchsortedfirst(tabs.ids, id)
    if index > length(tabs.ids) || tabs.ids[index] !== id
        insert!(tabs.ids, index, id)
        insert!(tabs.tabs.labels, index, chatlabel(id, agenthost(model.submit)))
        resettabs!(tabs)
    end
    model
end

restoreturns!(model, ::Nothing) = model
function restoreturns!(model, host::Host)
    state = hoststate(host)
    for session in conversations(state)
        register!(model, session.id)
        project!(model.views, session)
        for message in messages(state, session)
            project!(model.views, message, session.id; status="Complete")
        end
    end
    model.transcript.refresh = true
    refreshrequests!(model, host)
end

resettabs!(chat) = empty!(chat.tabs._tab_rects)

function drawtabs!(chat, selected, buffer, area)
    tabs = chat.tabs
    active, inactive = tstyle(:primary; bold=true), tstyle(:text_dim)
    style = tabs.tab_style
    tabs.tab_style = TabBarStyle(style.decoration, active, inactive, style.separator, style.overflow_char, inactive, style.tab_colors)
    set_value!(tabs, searchsortedfirst(chat.ids, selected))
    for (index, label) in enumerate(tabs.labels)
        spans = label::Vector{Span}
        spans[1] = Span(spans[1].content, index == tabs.active ? active : inactive)
    end
    render(tabs, area, buffer)
end

tabmouse!(model, event) = !(event.shift || event.alt || event.ctrl) && handle_mouse!(model.chat.tabs, event) === :changed && selecttab!(model)

function switchsession!(model, shift)
    tabs, ids = model.chat.tabs, terminalids(model)
    if length(ids) > 1
        set_value!(tabs, searchsortedfirst(ids, model.selected))
        handle_key!(tabs, KeyEvent(shift < 0 ? :left : :right))
        selecttab!(model)
    end
    model
end

function selecttab!(model)
    id = terminalids(model)[value(model.chat.tabs)]
    select!(model, id)
    terminalswitch(model.submit, id)
    true
end

function terminalstatus(snapshot)
    waiting = length(snapshot.pending) - 1
    queued = waiting > 0 ? "$(snapshot.status) · $waiting queued" : snapshot.status
    runlabel(queued, snapshot.running)
end

latestview(model, snapshot) = isempty(snapshot.turns) ? snapshot : model.views[last(snapshot.turns)]
