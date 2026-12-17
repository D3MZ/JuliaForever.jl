using Tachikoma
import Tachikoma: truncate_to_width, Cell, NoColor, previous_buf, toggle_mouse!, buf_index, WIDE_CHAR_PAD, set!, INPUT_IO, set_raw_mode!, terminal_size, KITTY_KEYBOARD_QUERY, KITTY_KEYBOARD_ON, SIXEL_AREA_PX, GRAPHICS_PROTOCOL, raw_capture_enabled, enable_raw_capture!, disable_raw_capture!, last_event_raw
import Tachikoma: init!, update!, should_quit, cleanup!, has_pending_output, task_queue, pre_render!, post_render!, handle_all_key_actions, set_wake!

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
include("accounts.jl")
include("agents.jl")
include("decisions.jl")

abstract type TerminalInterface <: Tachikoma.Model end

mutable struct Terminal{F,B,E,A,P,C} <: TerminalInterface
    submit::F
    views::Dict{Symbol,NamedTuple}
    chat::TerminalChat
    selected::Symbol
    panes::Dict{Symbol,ScrollPane}
    input::TextArea
    client::C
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
    picker::Union{Nothing,ThemePicker,SettingsPicker,AgentsPanel,LoginPicker,ChoicePicker{Val{:commands},String},ChoicePicker{ModelSelection,String}}
    catalogues::ModelCatalogues
    voice::Union{Nothing,TerminalVoice}
    web::P
    requests::Requests
    quit::Bool
end

const TerminalModel = Terminal
component(::Type{Terminal}, options) = launchterminal
dependencies(::Type{Terminal}) = (:keybindings, :notebook)
componentcategory(::Type{Terminal}) = "Interfaces"

function Terminal(submit, snapshot::NamedTuple; bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=Symbol(DEFAULTS.terminal.activity_style), mouse::Bool=DEFAULTS.terminal.mouse, web=nothing, slice_events=DEFAULTS.terminal.slice_events)
    snapshot = merge(terminalview(Session(snapshot.session)), (; styles=fill(:text, length(snapshot.lines))), snapshot)
    keys = voicekeys(bindingmap(bindings), terminalplugins(submit))
    model = Terminal(submit, Dict{Symbol,NamedTuple}(snapshot.session => snapshot), TerminalChat(snapshot.session), snapshot.session,
        Dict{Symbol,ScrollPane}(), TextArea(), NotebookClient(agenthost(submit)), UInt64(0),
        nothing, nothing, nothing, mouse, false, nothing, keys, keyhints(keys), Channel{Notice}(Inf), nothing, events,
        Lockable(Ref{Function}(Returns(false))), TerminalDisplay(), Performance(slice_events), TerminalActivity(describe, activity_style), TerminalPointer(), TerminalTranscript(), terminaltheme(submit), nothing, ModelCatalogues(), nothing, web, Requests(), false)
    author = openpage!(model)
    isempty(snapshot.draft) || replace!(author, snapshot.draft)
    model
end

Terminal(submit, session::Session; options...) = Terminal(submit, terminalview(session); options...)

include("notebook.jl")
include("loop.jl")
include("capabilities.jl")
include("input.jl")

performance(model::TerminalInterface) = model.performance
repairsink(model::Terminal) = repairsink(agenthost(model.submit))
needslogin(model::Terminal) = model.submit isa HostSubmission && needslogin(hoststate(model.submit.x).agent)
should_quit(model::Terminal) = model.quit
function cleanup!(model::Terminal)
    restoreinput!(model)
    model.picker isa LoginPicker && close(model.picker.kind.login)
    stopvoice!(model)
    publish!(model)
    close(model.client)
    drain(model.submission)
    model.display.open[] = false
    model.submit isa HostSubmission && model.events isa Channel && unsubscribe!(model.submit.x, model.events)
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
    chat = terminalowner(model.submit, handle.session)
    register!(model, chat)
    project!(model.views, handle.initial, chat)
    model.transcript.refresh = true
    select!(model, chat)
    (chat !== handle.session || handle.input isa UserMessage) && handle_key!(transcriptpane(model), KeyEvent(:end_key))
    attach!(model, handle, model.events)
end

attach!(model::Terminal, handle::RunHandle, ::Nothing) = forward!(model, handle.events)
attach!(model::Terminal, handle::RunHandle, ::Channel) = handle
attach!(model::Terminal, ::Val{:quit}) = model.quit = true
function attach!(model::Terminal, session::Session)
    register!(model, session.id)
    snapshot = get(model.views, session.id, nothing)
    model.views[session.id] = snapshot === nothing ? terminalview(session) : refreshview(snapshot, session, snapshot.status; usage=nothing)
    reset!(model.pointer)
    empty!(model.transcript)
    model.transcript.refresh = true
    select!(model, session.id)
end

function select!(model, session)
    if model.selected !== session
        publish!(model)
        clear!(model.input)
        reset!(model.pointer)
        pane = get(model.panes, model.selected, nothing)
        pane === nothing || set_content!(pane, String[])
        model.selected = session
        openpage!(model).reveal = true
        model.transcript.refresh = true
    end
    model
end

attach!(model::Terminal, value) = model.views[model.selected] = merge(model.views[model.selected], (; status=string(value)))

function pre_render!(model::TerminalInterface)
    monitor = performance(model)
    stage = framephase(model)
    prepare!(monitor, stage)
    stage === ChatFrames && applyadvice!(monitor)
    pump!(model)
end

framephase(::Terminal) = ChatFrames
frameage(::Terminal) = 0
isloading(::Terminal) = false

function post_render!(model::TerminalInterface)
    monitor = performance(model)
    lag = !iszero(monitor.budget) && observe!(monitor, frameage(model); loading=isloading(model))
    presented!(model, lag)
    monitor.finish = time_ns()
    model
end

function presented!(model::Terminal, lag)
    model.reports !== nothing && model.terminal.frame_count == 1 && probe!(model.reports, model.terminal)
    startweb!(model.web, model)
end

function pump!(model::Terminal)
    monitor = model.performance
    resizeterminal!(model.reports, model.terminal)

    sliced = monitor.slice_events && !iszero(monitor.budget)
    count = 0
    while count < 64 && isready(model.inbox) && (iszero(count) || !sliced || time_ns() - monitor.start < monitor.budget ÷ 2)
        update!(model, take!(model.inbox))
        count += 1
    end
    monitor.notices += count
    model
end

update!(model::Terminal, notice::Notice) = receive!(model, notice, Val(notice.kind))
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
    snapshot, updated = present!(model.views, notice, kind)
    register!(model, updated.chat)
    if updated.chat === model.selected
        if updated.lines !== snapshot.lines || updated.labels !== snapshot.labels
            model.transcript.refresh |= updated.source !== snapshot.source
            invalidate!(model.transcript, notice.session)
        elseif kind isa Union{Val{:started},Val{:snapshot}} || updated.streaming !== snapshot.streaming || updated.outbox !== snapshot.outbox
            invalidate!(model.transcript, notice.session)
            model.transcript.refresh |= kind isa Union{Val{:started},Val{:snapshot}}
        end
        prepare!(model, notice, kind)
    end
    model
end

prepare!(model::Terminal, notice, ::Val) = nothing
function prepare!(model::Terminal, notice, ::Val{:commit})
    primethumbnails!(model, notice)
    queuelabels!(Fix1(queue!, model), model.activity.describe, model.activity.labels, notice)
end

transcriptpane(model) = get!(() -> ScrollPane(String[]), model.panes, model.selected)
activepane(model) = @something model.hotkeys transcriptpane(model)

submit(callback, model, action, argument, draft) = callback(draft)
send!(model, callback, action, argument, draft) = attach!(model, submit(callback, model, action, argument, draft))
parsecommand(callback, text) = command(text)
terminalswitch(callback, session) = callback("/switch $session")
terminalsettings(callback) = nothing
palette(model::Terminal, decoration=get(model.display.sessions, model.selected, nothing)) = something(displaytheme(decoration), model.theme)

function Tachikoma.view(model::TerminalInterface, frame::Frame)
    monitor = performance(model)
    monitor.size = (frame.area.width, frame.area.height)
    monitor.view = time_ns()
    drawterminal!(model, frame)
    monitor.output = time_ns()
    frame
end

function drawterminal!(model, frame)
    sync!(model)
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

function drawterminalchat(model, frame, area)
    snapshot = model.views[model.selected]
    banner = model.requests.banner
    voice = model.voice !== nothing && isempty(banner)
    command = commanding(model)
    height = voice || command ? 1 : 0
    header, footer = area.height > height+2, area.height > height+1
    parts = [Fixed(Int(header)), Fill(), Fixed(min(length(banner), max(0, area.height - height - 3))), Fixed(height), Fixed(Int(footer))]
    title, transcript, decision, inputarea, foot = split_layout(Layout(Vertical, parts), area)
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
        something(pane, frame)
    elseif panel === nothing
        drawtranscript!(model, snapshot, transcript, frame)
    else
        drawworkspace!(model, decoration, panel, frame, transcript)
    end
    status = terminalstatus(snapshot)
    isempty(banner) || drawscreenlines!(frame.buffer, decision, banner, tstyle(:accent))
    if command && !voice
        if inputarea.width >= 2
            set_string!(frame.buffer, inputarea.x, inputarea.y, "❯ ", accent, inputarea)
            inputarea = margin(inputarea; left=min(2, inputarea.width - 1))
        end
        model.input.style = tstyle(:text)
        model.input.cursor_style = Style(; fg=theme().bg, bg=accent.fg)
        model.requests.composer = inputarea
        render(model.input, inputarea, frame.buffer)
    elseif voice
        drawvoice!(model.voice, frame.buffer, inputarea)
    end
    if footer
        stats = terminalfooter(latestview(model, snapshot), terminalsettings(model.submit))
        mouse = model.terminal !== nothing && model.terminal.mouse_enabled
        selecting = isselected(writer(model))
        stats = isempty(status) || status == "Complete" ? stats : "$status  $stats"
        shortcuts = fit(model.hints[1 + mouse + 2selecting], foot.width - textwidth(stats) - 2)
        render(StatusBar(left=[Span(stats, muted)], right=[Span(shortcuts, muted)]), foot, frame.buffer)
    end
    painted
end

function launchterminal(submit, initial=Session(:main); bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=Symbol(DEFAULTS.terminal.activity_style), mouse::Bool=DEFAULTS.terminal.mouse, web=nothing, slice_events=DEFAULTS.terminal.slice_events, options...)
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
include("application.jl")
