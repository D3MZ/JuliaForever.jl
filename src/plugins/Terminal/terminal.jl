import Tachikoma

include("Performance/performance.jl")
include("voice.jl")
include("usage.jl")
include("activity.jl")
include("selection.jl")
include("links.jl")
include("chat.jl")
include("Performance/inline.jl")
include("display.jl")
include("web.jl")
include("themes.jl")
include("choice.jl")
include("model.jl")
include("settings.jl")
include("agents.jl")

noticeinitial(notice::Notice) = noticeinitial(Val(notice.kind), notice)
noticeinitial(::Val{:started}, notice) = notice.value.initial
noticeinitial(::Val{:snapshot}, notice) = notice.value
noticeinitial(::Val, notice) = Session(notice.session)

function refreshterminal(snapshot, session, status; usage=snapshot.usage)
    account = get(snapshot, :account, nothing)
    updated = merge(terminalview(session; draft=snapshot.draft, status, usage, account), (; snapshot.outbox, snapshot.pending, snapshot.compaction, running=get(snapshot, :running, 0)))
    # Retain state only for the same calls, not a replacement session using the same ID.
    for (row, card) in updated.cards
        previous = get(snapshot.cards, row, nothing)
        previous === nothing && continue
        previous.key == card.key && previous.call === card.call || continue
        haskey(snapshot.labels, card.key) && (updated.labels[card.key] = snapshot.labels[card.key])
        card.key in snapshot.expanded && push!(updated.expanded, card.key)
        haskey(updated.groups, row) || continue
        key = groupkey(updated, row)
        key in snapshot.expanded && push!(updated.expanded, key)
        haskey(snapshot.clocks, key) && (updated.clocks[key] = snapshot.clocks[key])
    end
    updated
end

function present(snapshot, ::Val{:started}, handle)
    outbox = handle.input isa UserMessage ? [snapshot.outbox; handle.id => userline(handle.input)] : snapshot.outbox
    status, compaction = isempty(snapshot.pending) ? ("Running", nothing) : (snapshot.status, snapshot.compaction)
    merge(snapshot, (; outbox, pending=[snapshot.pending; handle.id], status, compaction))
end

clearecho(snapshot, run) = merge(snapshot, (; outbox=filter(entry -> first(entry) !== run, snapshot.outbox)))

function present(snapshot, ::Val{:commit}, commit)
    # A usage notice follows each commit. Until it arrives, use the committed history.
    usage = snapshot.usage isa AbstractString ? snapshot.usage : nothing
    next = refreshterminal(snapshot, restore(commit), "Running"; usage)
    clearecho(next, commit.run)
end

runstatus(snapshot, idle) = isempty(snapshot.pending) ? idle : "Running"

present(snapshot, ::Val{:finished}, session) = refreshterminal(snapshot, session, runstatus(snapshot, something(snapshot.compaction, "Complete")))
present(snapshot, ::Val{:failed}, status) = merge(snapshot, (; status=runstatus(snapshot, status), streaming=""))
function present(snapshot, notice::Notice, kind::Union{Val{:failed},Val{:finished}})
    pending = filter(!isequal(notice.run), snapshot.pending)
    next = present(merge(clearecho(snapshot, notice.run), (; pending)), kind, notice.value)
    activityfinish!(merge(next, (; compaction=nothing)), notice.run, notice.at_ns)
end
present(snapshot, notice::Notice, kind::Val) = present(snapshot, kind, notice.value)
present(snapshot, ::Val{:delta}, delta) = delta.kind === :text ? merge(snapshot, (; streaming=snapshot.streaming * terminaltext(delta.text), status="Streaming")) : snapshot
present(snapshot, ::Val{:compaction}, status) = merge(snapshot, (; status, compaction=status))
present(snapshot, ::Val{:tool_label}, value) = labelcard!(snapshot, value)
present(snapshot, ::Val{:status}, status) = merge(snapshot, (; status=string(status)))
present(snapshot, ::Val{:usage}, usage) = merge(snapshot, (; usage))
present(snapshot, ::Val, value) = snapshot

mutable struct Terminal{F,B,E,A,P} <: Tachikoma.Model
    submit::F
    views::Dict{Symbol,NamedTuple}
    chat::TerminalChat
    selected::Symbol
    panes::Dict{Symbol,Tachikoma.ScrollPane}
    input::Tachikoma.TextArea
    history::Vector{String}
    historyindex::Int
    unsent::String
    lastclear::UInt64
    hotkeys::Union{Nothing,Tachikoma.ScrollPane}
    terminal::Union{Nothing,Tachikoma.Terminal}
    reports::Union{Nothing,Set{Symbol}}
    mouse::Bool
    rawcapture::Bool
    paste::Union{Nothing,IOBuffer}
    bindings::B
    hints::NTuple{4,KeyHints}
    inbox::Channel{Notice}
    events::E
    wake::Base.Lockable{Base.RefValue{Function},ReentrantLock}
    display::TerminalDisplay
    performance::Performance
    activity::A
    pointer::TerminalPointer
    transcript::TerminalTranscript
    theme::Tachikoma.Theme
    picker::Union{Nothing,ThemePicker,SettingsPicker,AgentsPanel,ChoicePicker{Val{:commands}},ChoicePicker{ModelSelection}}
    catalogues::ModelCatalogues
    voice::Union{Nothing,TerminalVoice}
    web::P
    quit::Bool
end

const TerminalModel = Terminal

function Terminal(submit, snapshot::NamedTuple; bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=:grouped, mouse::Bool=true, web=nothing)
    defaults = (; styles=fill(:text, length(snapshot.lines)), cards=Dict{Int,TerminalCard}(), groups=Dict{Int,Vector{Int}}(),
        labels=Dict{CardKey,String}(), expanded=Set{ActivityKey}(), clocks=Dict{GroupKey,ActivityClock}(),
        outbox=Pair{Symbol,String}[], pending=Symbol[], compaction=nothing, usage=nothing, report=terminalreport(()))
    snapshot = merge(defaults, snapshot)
    keys = voicekeys(bindingmap(bindings), terminalplugins(submit))
    Terminal(submit, Dict{Symbol,NamedTuple}(snapshot.session => snapshot), TerminalChat(snapshot.session), snapshot.session,
        Dict{Symbol,Tachikoma.ScrollPane}(), Tachikoma.TextArea(text=snapshot.draft), String[], 1, "", UInt64(0),
        nothing, nothing, nothing, mouse, false, nothing, keys, keyhints(keys), Channel{Notice}(Inf), events,
        Base.Lockable(Ref{Function}(Returns(nothing))), TerminalDisplay(), Performance(), TerminalActivity(describe, activity_style), TerminalPointer(), TerminalTranscript(), terminaltheme(submit), nothing, ModelCatalogues(), nothing, web, false)
end

Terminal(submit, session::Session; options...) = Terminal(submit, terminalview(session); options...)

include("capabilities.jl")
include("input.jl")

performance(model::Terminal) = model.performance
Tachikoma.should_quit(model::Terminal) = model.quit
function Tachikoma.cleanup!(model::Terminal)
    restoreinput!(model)
    stopvoice!(model)
    model.display.open[] = false
    model.submit("/quit")
    nothing
end
Tachikoma.set_wake!(model::Terminal, wake::Function) = lock(callback -> callback[] = wake, model.wake)
Tachikoma.has_pending_output(model::Terminal) = isready(model.inbox)
Tachikoma.task_queue(model::Terminal) = model.activity.jobs

function queue!(model, notice)
    put!(model.inbox, notice)
    Base.invokelatest(lock(callback -> callback[], model.wake))
end

function forward!(model, events::Channel)
    Threads.@spawn for notice in events
        queue!(model, notice)
    end
end

forward!(model, events::Nothing) = events
function attach!(model::Terminal, handle::RunHandle)
    # Let the inbox apply :started in order with previous runs' notices.
    get!(() -> terminalview(handle.initial), model.views, handle.session)
    chat = terminalowner(model.submit, handle.session)
    register!(model, chat, handle.session)
    select!(model, chat)
    (chat !== handle.session || handle.input isa UserMessage) && Tachikoma.handle_key!(transcriptpane(model), Tachikoma.KeyEvent(:end_key))
    attach!(model, handle, model.events)
end

attach!(model::Terminal, handle::RunHandle, ::Nothing) = forward!(model, handle.events)
attach!(model::Terminal, handle::RunHandle, ::Channel) = handle
attach!(model::Terminal, ::Val{:quit}) = model.quit = true
function attach!(model::Terminal, session::Session)
    register!(model, session.id, session.id)
    snapshot = get(model.views, session.id, nothing)
    model.views[session.id] = snapshot === nothing ? terminalview(session) : refreshterminal(snapshot, session, snapshot.status; usage=nothing)
    reset!(model.pointer)
    empty!(model.transcript)
    select!(model, session.id)
end

function select!(model, session)
    if model.selected !== session
        reset!(model.pointer)
        pane = get(model.panes, model.selected, nothing)
        pane === nothing || Tachikoma.set_content!(pane, String[])
        model.selected = session
    end
    nothing
end

attach!(model::Terminal, value) = model.views[model.selected] = merge(model.views[model.selected], (; status=string(value)))

function Tachikoma.pre_render!(model::Terminal)
    prepare!(model.performance, ChatFrames)
    pump!(model)
end

function pump!(model::Terminal)
    resizeterminal!(model.reports, model.terminal)
    # Unlike one-shot tool labels, the provider, display and voice streams
    # need one ordered inbox with a bounded drain per frame.
    for _ in 1:64
        isready(model.inbox) || break
        Tachikoma.update!(model, take!(model.inbox))
    end
    nothing
end

Tachikoma.update!(model::Terminal, notice::Notice) = receive!(model, notice, Val(notice.kind))
Tachikoma.update!(model::Terminal, event::Tachikoma.TaskEvent{<:Notice}) = Tachikoma.update!(model, event.value)
function Tachikoma.update!(model::Terminal, event::Tachikoma.TaskEvent{ModelLookup})
    lookup = event.value
    model.catalogues[lookup.route] = lookup.catalogue
    acceptmodels!(model, model.picker, lookup)
    nothing
end
function Tachikoma.update!(model::Terminal, event::Tachikoma.TaskEvent{ModelCommand})
    (; chat, status) = event.value
    model.views[chat] = merge(model.views[chat], (; status))
    nothing
end
receive!(model, notice, ::Val{:terminal_voice}) = acceptvoice!(model, notice)
receive!(model, notice, ::Val{:terminal_display}) = acceptdisplay!(model, notice)
receive!(model, notice, ::Val{:web_link}) = link!(model.web, notice.value...)
receive!(model, notice, ::Val{:theme}) = selecttheme!(model, notice.value)

function receive!(model, notice, kind)
    snapshot = get!(() -> terminalview(noticeinitial(notice)), model.views, notice.session)
    chat = terminalowner(model.chat, notice)
    register!(model, chat, notice.session)
    updated = model.views[notice.session] = present(snapshot, notice, kind)
    calls = kind isa Val{:commit} && any(event -> event isa ToolRequests, notice.value.events)
    calls && activitycommit!(updated, notice.value, notice.at_ns)
    rememberchat!(model, chat, snapshot, updated)
    if chat === model.selected
        kind isa Val{:started} && collapseweb!(model, model.web)
        (updated.lines !== snapshot.lines || kind isa Val{:tool_label}) && invalidate!(model.transcript, notice.session)
        (updated.streaming !== snapshot.streaming || updated.outbox !== snapshot.outbox) && empty!(model.transcript.layouts)
        calls && queuelabels!(model.activity, notice, updated)
    end
    nothing
end

transcriptpane(model) = get!(() -> Tachikoma.ScrollPane(String[]), model.panes, model.selected)
activepane(model) = model.hotkeys === nothing ? transcriptpane(model) : model.hotkeys

terminalsubmit(callback, model, action, argument, draft) = callback(draft)
terminalcommand(callback, text) = command(text)
terminalswitch(callback, session) = callback("/switch $session")
terminalsettings(callback) = nothing
palette(model::Terminal, decoration=get(model.display.sessions, model.selected, nothing)) = something(displaytheme(decoration), model.theme)

function Tachikoma.view(model::Terminal, frame::Tachikoma.Frame)
    drawperf!(model.performance, frame.area) do
        drawterminal!(model, frame)
    end
end

function drawterminal!(model, frame)
    resettabs!(model.chat)
    resetweb!(model.web)
    decoration = get(model.display.sessions, model.selected, nothing)
    picker = model.picker
    theme = preview(picker, palette(model, decoration))
    withtheme(theme) do
        painted = drawsurface(model, frame, decoration, picker)
        painted === nothing && reset!(model.pointer)
        backdrop!(frame, theme)
    end
end

drawsurface(model, frame, decoration, ::Nothing) = decoratedterminal(drawterminalchat, model, frame, decoration)
drawsurface(model, frame, decoration, ::ThemePicker) = drawterminalchat(model, frame, frame.area)
drawsurface(model, frame, decoration, picker::SettingsPicker) = drawsettings!(picker, frame.area, frame.buffer)
drawsurface(model, frame, decoration, picker::ChoicePicker) = drawchoice!(picker, frame.area, frame.buffer)
drawsurface(model, frame, decoration, panel::AgentsPanel) = drawagents!(model, panel, frame)

function queuestatus(snapshot)
    waiting = length(snapshot.pending) - 1
    waiting > 0 ? "$(snapshot.status) · $waiting queued" : snapshot.status
end

function drawdivider!(buffer, area, label, style)
    Tachikoma.render(Tachikoma.Separator(; style), area, buffer)
    caption = Tachikoma.truncate_to_width(terminaltext(label, isprint), area.width - 4; ellipsis="")
    if !isempty(caption)
        padded = " $caption "
        slot = Tachikoma.center(area, textwidth(padded), 1)
        Tachikoma.set_string!(buffer, slot.x, slot.y, padded, style, slot)
    end
    nothing
end

function drawterminalchat(model, frame, area)
    snapshot = model.views[model.selected]
    header, footer, separator = area.height > 3, area.height > 2, area.height > 1
    height = model.voice === nothing ? clamp(length(model.input.lines), 1, min(5, max(1, area.height - 4))) : 1
    parts = [Tachikoma.Fixed(Int(header)), Tachikoma.Fill(), Tachikoma.Fixed(Int(separator)), Tachikoma.Fixed(height), Tachikoma.Fixed(Int(footer))]
    title, transcript, divider, inputarea, foot = Tachikoma.split_layout(Tachikoma.Layout(Tachikoma.Vertical, parts), area)
    decoration = get(model.display.sessions, model.selected, nothing)
    accent, muted = Tachikoma.tstyle(:primary), Tachikoma.tstyle(:text_dim)
    if header
        available = webbadge!(model.web, frame, title, accent)
        drawtabs!(model.chat, model.selected, frame.buffer, available)
    end
    panel = takeover(decoration)
    painted = if model.picker isa ThemePicker
        drawthemes!(model.picker, transcript, frame.buffer)
    elseif model.hotkeys !== nothing
        model.hotkeys.block = Tachikoma.Block(title="Hotkeys")
        Tachikoma.render(model.hotkeys, transcript, frame.buffer)
        pane = transcript.width > 2 && transcript.height > 2 ? model.hotkeys : nothing
        paint!(model.pointer, pane, nothing)
        pane
    elseif drawweb!(model.web, frame, transcript, accent, muted)
        nothing
    elseif panel === nothing
        drawtranscript!(model, snapshot, transcript, frame)
    else
        drawworkspace!(model, decoration, panel, frame, transcript)
    end
    status = decoration === nothing || isempty(decoration.notice) ? terminalstatus(snapshot) : decoration.notice
    separator && divider.width >= 4 && drawdivider!(frame.buffer, divider, status, muted)
    if model.voice === nothing
        if inputarea.width >= 2
            Tachikoma.set_string!(frame.buffer, inputarea.x, inputarea.y, "❯ ", accent, inputarea)
            inputarea = Tachikoma.margin(inputarea; left=min(2, inputarea.width - 1))
        end
        model.input.style = Tachikoma.tstyle(:text)
        model.input.cursor_style = Tachikoma.Style(; fg=Tachikoma.theme().bg, bg=accent.fg)
        Tachikoma.render(model.input, inputarea, frame.buffer)
    else
        drawvoice!(model.voice, frame.buffer, inputarea)
    end
    if footer
        stats = terminalfooter(latestview(model, snapshot), terminalsettings(model.submit))
        mouse = model.terminal !== nothing && model.terminal.mouse_enabled
        selecting = selection(model.pointer.gesture) !== nothing
        shortcuts = fit(model.hints[1 + mouse + 2selecting], foot.width - textwidth(stats) - 2)
        Tachikoma.render(Tachikoma.StatusBar(left=[Tachikoma.Span(stats, muted)], right=[Tachikoma.Span(shortcuts, muted)]), foot, frame.buffer)
    end
    painted
end

function launchterminal(submit, initial=Session(:main); bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=:grouped, mouse::Bool=true, web=nothing, options...)
    model = Terminal(submit, initial; bindings, events, describe, activity_style, mouse, web)
    try
        terminalapp(model; options...)
    finally
        restoreinput!(model)
        stopweb!(web)
    end
end

terminalbuffer(snapshot; options...) = terminalbuffer(Terminal(Returns(nothing), snapshot); options...)

function terminalbuffer(model::Terminal; width=120, height=36)
    backend = Tachikoma.TestBackend(width, height)
    frame = Tachikoma.Frame(backend.buf, backend.buf.area, Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    Tachikoma.view(model, frame)
    backend
end

function renderterminal(path, snapshot; width=120, height=36)
    backend = terminalbuffer(snapshot; width, height)
    Tachikoma.export_svg(String(path), width, height, [copy(backend.buf.content)], [0.0]; cell_w=10, cell_h=20)
end

include("workspace.jl")
include("Intro/intro.jl")
include("Performance/service.jl")

builtin!(:terminal, _ -> launchterminal; name="Terminal", description="Launch the interactive terminal interface.", category="Interfaces")
