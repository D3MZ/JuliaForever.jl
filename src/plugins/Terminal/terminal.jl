
const HostSubmission = Fix1{typeof(submit),<:Host}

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
include("decisions.jl")

noticeinitial(notice::Notice) = noticeinitial(Val(notice.kind), notice)
noticeinitial(::Val{:started}, notice) = notice.value.initial
noticeinitial(::Val{:snapshot}, notice) = notice.value
noticeinitial(::Val, notice) = Session(notice.session)

function refreshterminal(snapshot, session, status; usage=snapshot.usage)
    account = get(snapshot, :account, nothing)
    updated = merge(terminalview(session; draft=snapshot.draft, status, usage, account), (; snapshot.outbox, snapshot.pending, snapshot.compaction, running=get(snapshot, :running, 0)))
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

    usage = snapshot.usage isa AbstractString ? snapshot.usage : nothing
    next = refreshterminal(snapshot, restore(commit), "Running"; usage)
    clearecho(next, commit.run)
end

function present(snapshot, notice::Notice, kind::Union{Val{:failed},Val{:finished}})
    status = kind isa Val{:finished} ? something(snapshot.compaction, "Complete") : notice.value
    next = finishprojection(clearecho(snapshot, notice.run), notice.run, status)
    kind isa Val{:finished} && (next = refreshterminal(next, notice.value, next.status))
    activityfinish!(merge(next, (; compaction=nothing)), notice.run, notice.at_ns)
end
present(snapshot, notice::Notice, kind::Val) = present(snapshot, kind, notice.value)
present(snapshot, ::Val{:snapshot}, session) = refreshterminal(snapshot, session, "Complete")
present(snapshot, ::Val{:delta}, delta) = delta.kind === :text ? merge(snapshot, (; streaming=snapshot.streaming * sanitize(delta.text), status="Streaming")) : snapshot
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
    panes::Dict{Symbol,ScrollPane}
    input::TextArea
    history::Vector{String}
    historyindex::Int
    unsent::String
    lastclear::UInt64
    hotkeys::Union{Nothing,ScrollPane}
    terminal::Union{Nothing,Tachikoma.Terminal}
    reports::Union{Nothing,Set{Symbol}}
    mouse::Bool
    rawcapture::Bool
    paste::Union{Nothing,IOBuffer}
    bindings::B
    hints::NTuple{4,KeyHints}
    inbox::Channel{Notice}
    submission::Union{Nothing,Task}
    events::E
    wake::Lockable{RefValue{Function},ReentrantLock}
    display::TerminalDisplay
    performance::Performance
    activity::A
    pointer::TerminalPointer
    transcript::TerminalTranscript
    theme::Theme
    picker::Union{Nothing,ThemePicker,SettingsPicker,AgentsPanel,ChoicePicker{Val{:commands}},ChoicePicker{ModelSelection}}
    catalogues::ModelCatalogues
    voice::Union{Nothing,TerminalVoice}
    web::P
    requests::Requests
    quit::Bool
end

const TerminalModel = Terminal

function Terminal(submit, snapshot::NamedTuple; bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=:grouped, mouse::Bool=true, web=nothing, slice_events=DEFAULTS.terminal.slice_events)
    snapshot = merge(terminalview(Session(snapshot.session)), (; styles=fill(:text, length(snapshot.lines))), snapshot)
    keys = voicekeys(bindingmap(bindings), terminalplugins(submit))
    Terminal(submit, Dict{Symbol,NamedTuple}(snapshot.session => snapshot), TerminalChat(snapshot.session), snapshot.session,
        Dict{Symbol,ScrollPane}(), TextArea(text=snapshot.draft), String[], 1, "", UInt64(0),
        nothing, nothing, nothing, mouse, false, nothing, keys, keyhints(keys), Channel{Notice}(Inf), nothing, events,
        Lockable(Ref{Function}(Returns(false))), TerminalDisplay(), Performance(slice_events), TerminalActivity(describe, activity_style), TerminalPointer(), TerminalTranscript(), terminaltheme(submit), nothing, ModelCatalogues(), nothing, web, Requests(), false)
end

Terminal(submit, session::Session; options...) = Terminal(submit, terminalview(session); options...)

include("loop.jl")
include("capabilities.jl")
include("input.jl")

performance(model::Terminal) = model.performance
repairsink(model::Terminal) = repairsink(agenthost(model.submit))
should_quit(model::Terminal) = model.quit
function cleanup!(model::Terminal)
    restoreinput!(model)
    stopvoice!(model)
    drain(model.submission)
    model.display.open[] = false
    model.submit("/quit")
    model
end
set_wake!(model::Terminal, wake::Function) = lock(callback -> callback[] = wake, model.wake)
has_pending_output(model::Terminal) = isready(model.inbox)
task_queue(model::Terminal) = model.activity.jobs

function queue!(model, notice)
    put!(model.inbox, notice)
    invokelatest(lock(callback -> callback[], model.wake))
    notice
end

function forward!(model, events::Channel)
    Threads.@spawn for notice in events
        queue!(model, notice)
    end
end

forward!(model, ::Nothing) = model
function attach!(model::Terminal, handle::RunHandle)

    get!(() -> terminalview(handle.initial), model.views, handle.session)
    chat = terminalowner(model.submit, handle.session)
    register!(model, chat, handle.session)
    select!(model, chat)
    (chat !== handle.session || handle.input isa UserMessage) && handle_key!(transcriptpane(model), KeyEvent(:end_key))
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
        pane === nothing || set_content!(pane, String[])
        model.selected = session
    end
    model
end

attach!(model::Terminal, value) = model.views[model.selected] = merge(model.views[model.selected], (; status=string(value)))

function pre_render!(model::Terminal)
    prepare!(model.performance, ChatFrames)
    applyadvice!(model.performance)
    pump!(model)
end

function pump!(model::Terminal)
    monitor = model.performance
    resizeterminal!(model.reports, model.terminal)

    for _ in 1:64
        isready(model.inbox) || break
        update!(model, take!(model.inbox))
        monitor.notices += 1
        monitor.slice_events && !iszero(monitor.budget) && time_ns() - monitor.start >= monitor.budget ÷ 2 && break
    end
    model
end

update!(model::Terminal, notice::Notice) = receive!(model, notice, Val(notice.kind))
update!(model::Terminal, event::TaskEvent{<:Notice}) = update!(model, event.value)
function update!(model::Terminal, event::TaskEvent{ModelLookup})
    lookup = event.value
    model.catalogues[lookup.route] = lookup.catalogue
    acceptmodels!(model, model.picker, lookup)
    model
end
function update!(model::Terminal, event::TaskEvent{ModelCommand})
    (; chat, status) = event.value
    model.views[chat] = merge(model.views[chat], (; status))
    model
end
receive!(model, notice, ::Val{:terminal_voice}) = acceptvoice!(model, notice)
receive!(model, notice, ::Val{:terminal_display}) = acceptdisplay!(model, notice)
receive!(model, notice, ::Val{:web_link}) = link!(model, model.web, notice.value...)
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
        (updated.lines !== snapshot.lines || kind isa Val{:tool_label}) && invalidate!(model.transcript, notice.session)
        (updated.streaming !== snapshot.streaming || updated.outbox !== snapshot.outbox) && empty!(model.transcript.layouts)
        primethumbnails!(model, notice, kind)
        calls && queuelabels!(model.activity, notice, updated)
    end
    model
end

transcriptpane(model) = get!(() -> ScrollPane(String[]), model.panes, model.selected)
activepane(model) = model.hotkeys === nothing ? transcriptpane(model) : model.hotkeys

submit(callback, model, action, argument, draft) = callback(draft)
send!(model, callback, action, argument, draft) = attach!(model, submit(callback, model, action, argument, draft))
parsecommand(callback, text) = command(text)
terminalswitch(callback, session) = callback("/switch $session")
terminalsettings(callback) = nothing
palette(model::Terminal, decoration=get(model.display.sessions, model.selected, nothing)) = something(displaytheme(decoration), model.theme)

function Tachikoma.view(model::Terminal, frame::Frame)
    drawperf!(model.performance, frame.area) do
        drawterminal!(model, frame)
    end
end

function drawterminal!(model, frame)
    model.requests.composer = Rect()
    resettabs!(model.chat)
    resetweb!(model.web)
    decoration = get(model.display.sessions, model.selected, nothing)
    picker = model.picker
    theme = preview(picker, palette(model, decoration))
    withtheme(theme) do
        painted = drawsurface(model, frame, decoration, picker)
        painted isa Union{TerminalViewport,ScrollPane} || reset!(model.pointer)
        backdrop!(frame, theme)
        isempty(model.requests.screens) || capture!(model.requests, frame, model.requests.composer)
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
    render(Separator(; style), area, buffer)
    caption = truncate_to_width(sanitize(label, isprint), area.width - 4; ellipsis="")
    if !isempty(caption)
        padded = " $caption "
        slot = center(area, textwidth(padded), 1)
        set_string!(buffer, slot.x, slot.y, padded, style, slot)
    end
    buffer
end

function drawterminalchat(model, frame, area)
    snapshot = model.views[model.selected]
    header, footer, separator = area.height > 3, area.height > 2, area.height > 1
    banner = model.requests.banner
    voice = model.voice !== nothing && isempty(banner)
    height = !voice ? clamp(length(model.input.lines), 1, min(5, max(1, area.height - 4))) : 1
    parts = [Fixed(Int(header)), Fill(), Fixed(Int(separator)), Fixed(min(length(banner), max(0, area.height - height - 3))), Fixed(height), Fixed(Int(footer))]
    title, transcript, divider, decision, inputarea, foot = split_layout(Layout(Vertical, parts), area)
    decoration = get(model.display.sessions, model.selected, nothing)
    accent, muted = tstyle(:primary), tstyle(:text_dim)
    if header
        available = webbadge!(model.web, frame, title, accent)
        drawtabs!(model.chat, model.selected, frame.buffer, available)
    end
    panel = takeover(decoration)
    painted = if model.picker isa ThemePicker
        drawthemes!(model.picker, transcript, frame.buffer)
    elseif model.hotkeys !== nothing
        render(model.hotkeys, transcript, frame.buffer)
        pane = transcript.width > 2 && transcript.height > 2 ? model.hotkeys : nothing
        paint!(model.pointer, pane, nothing)
        pane === nothing ? frame : pane
    elseif panel === nothing
        drawtranscript!(model, snapshot, transcript, frame)
    else
        drawworkspace!(model, decoration, panel, frame, transcript)
    end
    status = decoration === nothing || isempty(decoration.notice) ? terminalstatus(snapshot) : decoration.notice
    separator && divider.width >= 4 && drawdivider!(frame.buffer, divider, status, muted)
    isempty(banner) || drawscreenlines!(frame.buffer, decision, banner, tstyle(:accent))
    if !voice
        if inputarea.width >= 2
            set_string!(frame.buffer, inputarea.x, inputarea.y, "❯ ", accent, inputarea)
            inputarea = margin(inputarea; left=min(2, inputarea.width - 1))
        end
        model.input.style = tstyle(:text)
        model.input.cursor_style = Style(; fg=theme().bg, bg=accent.fg)
        model.requests.composer = inputarea
        render(model.input, inputarea, frame.buffer)
    else
        drawvoice!(model.voice, frame.buffer, inputarea)
    end
    if footer
        stats = terminalfooter(latestview(model, snapshot), terminalsettings(model.submit))
        mouse = model.terminal !== nothing && model.terminal.mouse_enabled
        selecting = selection(model.pointer.gesture) !== nothing
        shortcuts = fit(model.hints[1 + mouse + 2selecting], foot.width - textwidth(stats) - 2)
        render(StatusBar(left=[Span(stats, muted)], right=[Span(shortcuts, muted)]), foot, frame.buffer)
    end
    painted
end

function launchterminal(submit, initial=Session(:main); bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=:grouped, mouse::Bool=true, web=nothing, slice_events=DEFAULTS.terminal.slice_events, options...)
    model = Terminal(submit, initial; bindings, events, describe, activity_style, mouse, web, slice_events)
    try
        terminalapp(model; options...)
    finally
        restoreinput!(model)
        stopweb!(web)
    end
end

terminalbuffer(snapshot; options...) = terminalbuffer(Terminal(identity, snapshot); options...)

function terminalbuffer(model::Terminal; width=120, height=36)
    backend = TestBackend(width, height)
    frame = Frame(backend.buf, backend.buf.area, GraphicsRegion[], PixelSnapshot[])
    Tachikoma.view(model, frame)
    backend
end

function renderterminal(path, snapshot; width=120, height=36)
    backend = terminalbuffer(snapshot; width, height)
    export_svg(String(path), width, height, [copy(backend.buf.content)], [0.0]; cell_w=10, cell_h=20)
    path
end

include("workspace.jl")
include("Intro/intro.jl")
include("Performance/replay.jl")

component(::Type{Terminal}, options) = launchterminal
componentcategory(::Type{Terminal}) = "Interfaces"
