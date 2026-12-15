struct TerminalChat
    owners::Dict{Symbol,Symbol}
    turns::Dict{Symbol,Vector{Symbol}}
    ids::Vector{Symbol}
    tabs::TabBar{BracketTabs}
end

chatlabel(id) = [Span(sanitize(string(id), isprint), RESET)]
TerminalChat(id::Symbol) = TerminalChat(Dict{Symbol,Symbol}(), Dict(id => Symbol[]), [id], TabBar([chatlabel(id)]; focused=true))
terminalowner(submit, id) = id
terminalowner(callback::HostSubmission, id) = owner(callback.x, id)
terminalowner(chat::TerminalChat, notice::Notice) = get(chat.owners, notice.session, notice.chat)
terminalids(model) = model.chat.ids
terminalturns(chat, id) = get(chat.turns, id, ())
terminalslots(chat, id) = Iterators.flatten(((id,), terminalturns(chat, id)))

function register!(model, chat, id)
    tabs = model.chat
    turns = get!(tabs.turns, chat) do
        index = searchsortedfirst(tabs.ids, chat)
        insert!(tabs.ids, index, chat)
        insert!(tabs.tabs.labels, index, chatlabel(chat))
        resettabs!(tabs)
        Symbol[]
    end
    if chat !== id && !haskey(model.chat.owners, id)
        model.chat.owners[id] = chat
        push!(turns, id)
        get!(() -> terminalview(Session(chat)), model.views, chat)
        empty!(model.transcript.layouts)
    end
    model
end

restoreturns!(model, ::Nothing) = model
function restoreturns!(model, host::Host)
    state = hoststate(host)
    for session in conversations(state)
        chat = session.id
        get!(() -> terminalview(session), model.views, chat)
        register!(model, chat, chat)
        for id in messageids(session)
            get!(() -> terminalview(state.sessions[id]; status="Complete"), model.views, id)
            register!(model, chat, id)
        end
    end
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

function rememberchat!(model, chat, previous, snapshot)
    if chat !== snapshot.session
        root = model.views[chat]
        running = root.running + !isempty(snapshot.pending) - !isempty(previous.pending)
        lastreply = isempty(snapshot.lastreply) ? root.lastreply : snapshot.lastreply
        model.views[chat] = merge(root, (; snapshot.status, lastreply, running))
    end
    model
end

function terminalstatus(snapshot)
    waiting = length(snapshot.pending) - 1
    queued = waiting > 0 ? "$(snapshot.status) · $waiting queued" : snapshot.status
    runlabel(queued, snapshot.running)
end

function latestview(model, snapshot)
    turns = terminalturns(model.chat, snapshot.session)
    isempty(turns) ? snapshot : model.views[last(turns)]
end
