struct TerminalChat
    owners::Dict{Symbol,Symbol}
    turns::Dict{Symbol,Vector{Symbol}}
    ids::Vector{Symbol}
    tabs::Tachikoma.TabBar{Tachikoma.BracketTabs}
end

chatlabel(id) = [Tachikoma.Span(filter(isprint, terminaltext(string(id))), Tachikoma.RESET)]
TerminalChat(id::Symbol) = TerminalChat(Dict{Symbol,Symbol}(), Dict(id => Symbol[]), [id], Tachikoma.TabBar([chatlabel(id)]; focused=true))
terminalowner(submit, id) = id
terminalowner(callback::Base.Fix1{typeof(submit),H}, id) where {H<:Host} = owner(callback.x, id)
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
    nothing
end

resettabs!(chat) = empty!(chat.tabs._tab_rects)

function drawtabs!(chat::TerminalChat, selected, buffer, area)
    tabs = chat.tabs
    active, inactive = Tachikoma.tstyle(:primary; bold=true), Tachikoma.tstyle(:text_dim)
    style = tabs.tab_style
    tabs.tab_style = Tachikoma.TabBarStyle(style.decoration, active, inactive, style.separator, style.overflow_char, inactive, style.tab_colors)
    Tachikoma.set_value!(tabs, searchsortedfirst(chat.ids, selected))
    for (index, label) in enumerate(tabs.labels)
        spans = label::Vector{Tachikoma.Span}
        spans[1] = Tachikoma.Span(spans[1].content, index == tabs.active ? active : inactive)
    end
    Tachikoma.render(tabs, area, buffer)
end

function tabmouse!(model, event)
    !(event.shift || event.alt || event.ctrl) && Tachikoma.handle_mouse!(model.chat.tabs, event) === :changed && selecttab!(model)
end

function switchsession!(model, shift)
    tabs, ids = model.chat.tabs, terminalids(model)
    if length(ids) > 1
        Tachikoma.set_value!(tabs, searchsortedfirst(ids, model.selected))
        Tachikoma.handle_key!(tabs, Tachikoma.KeyEvent(shift < 0 ? :left : :right))
        selecttab!(model)
    end
    nothing
end

function selecttab!(model)
    id = terminalids(model)[Tachikoma.value(model.chat.tabs)]
    select!(model, id)
    collapseweb!(model, model.web)
    terminalswitch(model.submit, id)
    true
end

function rememberchat!(model, chat, previous, snapshot)
    if chat !== snapshot.session
        root = model.views[chat]
        running = get(root, :running, 0) + !isempty(snapshot.pending) - !isempty(previous.pending)
        lastreply = isempty(snapshot.lastreply) ? root.lastreply : snapshot.lastreply
        model.views[chat] = merge(root, (; snapshot.status, lastreply, running))
    end
    nothing
end

function terminalstatus(model, snapshot)
    active = get(snapshot, :running, 0)
    active > 1 ? "$active running" : (active == 1 ? "Running" : queuestatus(snapshot))
end

function latestview(model, snapshot)
    turns = terminalturns(model.chat, snapshot.session)
    isempty(turns) ? snapshot : model.views[last(turns)]
end
