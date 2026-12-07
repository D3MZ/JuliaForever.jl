import Tachikoma

include("voice.jl")
include("usage.jl")
include("activity.jl")
include("selection.jl")
include("links.jl")
include("display.jl")

# Keep bracketed paste, but don't let alternate-screen scrolling masquerade as
# Up/Down (draft history) when the terminal owns the mouse. Restore its mode on exit.
const TERMINAL_INPUT_ON = "\e[?2004h\e[?1007s\e[?1007l"
const TERMINAL_INPUT_OFF = "\e[?2004l\e[?1007r"

keycommand(event::Tachikoma.KeyEvent, bindings=DEFAULTKEYBINDINGS) = keycommand((event.key, event.char), bindings)
noticeinitial(notice::Notice) = noticeinitial(Val(notice.kind), notice)
noticeinitial(::Val{:started}, notice) = notice.value.initial
noticeinitial(::Val, notice) = Session(notice.session)

present(snapshot, notice::Notice) = present(snapshot, notice, Val(notice.kind))
function refreshterminal(snapshot, session, status; usage=snapshot.usage)
    updated = merge(terminalview(session; draft=snapshot.draft, status, usage), (; snapshot.outbox, snapshot.pending, snapshot.compaction))
    if haskey(snapshot, :cards)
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
present(snapshot, notice::Notice, kind::Val{:commit}) =
    activitycommit!(present(snapshot, kind, notice.value), notice.value, notice.at_ns)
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

mutable struct Terminal{F,B,E,A} <: Tachikoma.Model
    submit::F
    views::Dict{Symbol,NamedTuple}
    selected::Symbol
    panes::Dict{Symbol,Tachikoma.ScrollPane}
    input::Tachikoma.TextArea
    history::Vector{String}
    historyindex::Int
    unsent::String
    lastclear::UInt64
    hotkeys::Union{Nothing,Tachikoma.ScrollPane}
    terminal::Union{Nothing,Tachikoma.Terminal}
    paste::Union{Nothing,IOBuffer}
    bindings::B
    inbox::Channel{Notice}
    events::E
    wake::Base.Lockable{Base.RefValue{Function},ReentrantLock}
    display::TerminalDisplay
    activity::A
    pointer::TerminalPointer
    voice::Union{Nothing,TerminalVoice}
    quit::Bool
end

const TerminalModel = Terminal

function Terminal(submit, snapshot::NamedTuple; bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=:grouped)
    defaults = (; styles=fill(:text, length(snapshot.lines)), cards=Dict{Int,TerminalCard}(), groups=Dict{Int,Vector{Int}}(),
        labels=Dict{CardKey,String}(), expanded=Set{ActivityKey}(), clocks=Dict{GroupKey,ActivityClock}(),
        outbox=Pair{Symbol,String}[], pending=Symbol[], compaction=nothing, usage=nothing, report=terminalreport(()))
    snapshot = merge(defaults, snapshot)
    model = Terminal(submit, Dict{Symbol,NamedTuple}(snapshot.session => snapshot), snapshot.session,
        Dict{Symbol,Tachikoma.ScrollPane}(), Tachikoma.TextArea(text=snapshot.draft), String[], 1, "", UInt64(0),
        nothing, nothing, nothing, voicekeys(bindingmap(bindings), terminalplugins(submit)), Channel{Notice}(Inf), events,
        Base.Lockable(Ref{Function}(Returns(nothing))), TerminalDisplay(), TerminalActivity(describe, activity_style), TerminalPointer(), nothing, false)
    forward!(model, events)
    model
end

Terminal(submit, session::Session; options...) = Terminal(submit, terminalview(session); options...)

Tachikoma.should_quit(model::Terminal) = model.quit
function Tachikoma.cleanup!(model::Terminal)
    stopvoice!(model)
    model.display.open[] = false
    model.submit("/quit")
end
Tachikoma.set_wake!(model::Terminal, wake::Function) = lock(callback -> callback[] = wake, model.wake)
Tachikoma.has_pending_output(model::Terminal) = isready(model.inbox)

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
    model.selected === handle.session || viewport!(model.pointer, nothing)
    model.selected = handle.session
    handle.input isa UserMessage && Tachikoma.handle_key!(transcriptpane(model), Tachikoma.KeyEvent(:end_key))
    attach!(model, handle, model.events)
end

attach!(model::Terminal, handle::RunHandle, ::Nothing) = forward!(model, handle.events)
attach!(model::Terminal, handle::RunHandle, ::Channel) = handle
attach!(model::Terminal, ::Val{:quit}) = model.quit = true
function attach!(model::Terminal, session::Session)
    snapshot = get(model.views, session.id, nothing)
    model.views[session.id] = snapshot === nothing ? terminalview(session) : refreshterminal(snapshot, session, snapshot.status; usage=nothing)
    viewport!(model.pointer, nothing)
    model.selected = session.id
end
attach!(model::Terminal, value) = model.views[model.selected] = merge(model.views[model.selected], (; status=string(value)))

function Tachikoma.pre_render!(model::Terminal)
    # Always return to the input/render loop, even if background runs keep
    # filling the inbox faster than we can display their updates.
    for _ in 1:64
        isready(model.inbox) || break
        notice = take!(model.inbox)
        if notice.kind === :terminal_voice
            acceptvoice!(model, notice)
            continue
        elseif notice.kind === :terminal_display
            acceptdisplay!(model, notice)
            continue
        end
        snapshot = get!(() -> terminalview(noticeinitial(notice)), model.views, notice.session)
        updated = model.views[notice.session] = present(snapshot, notice)
        notice.session === model.selected && notice.kind === :commit &&
            any(event -> event isa ToolRequests, notice.value.events) && queuelabels!(model, notice, updated)
    end
end

function Tachikoma.update!(model::Terminal, event::Tachikoma.KeyEvent)
    (model.quit || event.action === Tachikoma.key_release) && return
    raw = model.terminal === nothing ? "" : String(copy(Tachikoma.last_event_raw()))
    if model.paste !== nothing
        if raw == "\e[201~"
            draft = String(take!(model.paste))
            model.paste = nothing
            model.hotkeys === nothing && insertdraft!(model.input, draft)
        else
            write(model.paste, raw)
        end
        return
    elseif raw == "\e[200~"
        model.paste = IOBuffer()
        model.lastclear = 0
        return
    end
    key = terminalkey((event.key, event.char), raw)
    action = keycommand(key, model.bindings)
    action !== :mouse && voicekey!(model, action) && return
    action === :clear || (model.lastclear = 0)
    if model.hotkeys !== nothing && action ∉ (:cancel, :hotkeys, :history, :scroll, :top, :bottom, :line_start, :line_end, :clear, :mouse)
        return
    end
    terminalaction!(model, Val(action), Tachikoma.KeyEvent(key..., event.action))
end

function Tachikoma.update!(model::Terminal, event::Tachikoma.MouseEvent)
    model.paste === nothing || return write(model.paste, Tachikoma.last_event_raw())
    if !model.quit && (model.terminal === nothing || model.terminal.mouse_enabled)
        if Tachikoma.handle_mouse!(activepane(model), event)
            viewport!(model.pointer, nothing)
        else
            gesture!(model, model.pointer.viewport, event)
        end
    end
    nothing
end

function terminalaction!(model, ::Val{:mouse}, event)
    terminal = model.terminal
    if terminal !== nothing && (!terminal.kitty_keyboard || event.action === Tachikoma.key_press)
        # A scrollbar drag won't receive button-up once mouse reporting is off.
        release = Tachikoma.MouseEvent(0, 0, Tachikoma.mouse_left, Tachikoma.mouse_release, false, false, false)
        Tachikoma.handle_mouse!(activepane(model), release)
        viewport!(model.pointer, nothing)
        Tachikoma.toggle_mouse!(terminal)
    end
    nothing
end

terminalaction!(model, ::Val{:dictate}, event) = startvoice!(model, :dictate)
terminalaction!(model, ::Val{:voice}, event) = startvoice!(model, :voice)
terminalaction!(model, ::Val{:tool_details}, event) = tooltoggle!(model, nothing)
terminalaction!(model, ::Val{:edit}, event) = Tachikoma.handle_key!(model.input, event)
terminalaction!(model, ::Val{:scroll}, event) = scrollkey!(model, event)
terminalaction!(model, ::Val{:top}, event) = scrollkey!(model, :home)
terminalaction!(model, ::Val{:bottom}, event) = scrollkey!(model, :end_key)
scrollkey!(model, key::Symbol) = scrollkey!(model, Tachikoma.KeyEvent(key))
function scrollkey!(model, event::Tachikoma.KeyEvent)
    viewport!(model.pointer, nothing)
    Tachikoma.handle_key!(activepane(model), event)
    nothing
end
terminalaction!(model, ::Val{:quit}, event) = model.quit = true
terminalaction!(model, ::Val{:next}, event) = switchsession!(model, 1)
terminalaction!(model, ::Val{:previous}, event) = switchsession!(model, -1)
terminalaction!(model, ::Val{:thinking}, event) = attach!(model, model.submit("/thinking next"))

function terminalaction!(model, ::Val{:cancel}, event)
    if model.pointer.gesture !== nothing
        model.pointer.gesture = nothing
    else
        model.hotkeys === nothing ? attach!(model, model.submit("/cancel")) : (model.hotkeys = nothing)
    end
end

function terminalaction!(model, ::Val{:clear}, event)
    if model.hotkeys !== nothing
        model.hotkeys = nothing
    elseif !iszero(model.lastclear) && time_ns() - model.lastclear < 500_000_000
        model.quit = true
    else
        Tachikoma.clear!(model.input)
        model.historyindex = length(model.history) + 1
        model.lastclear = time_ns()
    end
end

function terminalaction!(model, ::Val{:exit}, event)
    isempty(Tachikoma.text(model.input)) ? (model.quit = true) : editkey!(model, :delete)
end

function terminalaction!(model, ::Val{:hotkeys}, event)
    viewport!(model.pointer, nothing)
    model.hotkeys = model.hotkeys === nothing ? Tachikoma.ScrollPane(bindinghelp(model.bindings); word_wrap=true, following=false, block=Tachikoma.Block(title="Hotkeys")) : nothing
end

function terminalaction!(model, ::Val{:model}, event)
    isempty(Tachikoma.text(model.input)) && Tachikoma.set_text!(model.input, "/model ")
end

function terminalaction!(model, ::Val{:copy}, event)
    terminal = model.terminal
    range = selection(model.pointer.gesture)
    selected = range !== nothing && terminal !== nothing
    text = selected ? selectiontext(Tachikoma.previous_buf(terminal), model.pointer.viewport.area, range) : get(model.views[model.selected], :lastreply, "")
    message = selected ? "selected text" : "last assistant reply"
    if isempty(text)
        attach!(model, "No $message to copy.")
    else
        available = terminal !== nothing && Tachikoma.clipboard_copy!(terminal, text) !== :none
        attach!(model, available ? "Copied $message." : "Clipboard unavailable.")
    end
end

function terminalaction!(model, ::Val{:history}, event)
    model.hotkeys === nothing || return scrollkey!(model, event.key)
    input = model.input
    up = event.key === :up
    if up ? input.cursor_row > 1 : input.cursor_row < length(input.lines)
        return Tachikoma.handle_key!(input, event)
    end
    endindex = length(model.history) + 1
    index = clamp(model.historyindex + (up ? -1 : 1), 1, endindex)
    index == model.historyindex && return
    model.historyindex == endindex && (model.unsent = Tachikoma.text(input))
    model.historyindex = index
    Tachikoma.set_text!(input, index == endindex ? model.unsent : model.history[index])
    up && (input.cursor_row = 1; input.cursor_col = length(first(input.lines)))
end

function terminalaction!(model, ::Val{:complete}, event)
    draft = Tachikoma.text(model.input)
    isempty(draft) && return switchsession!(model, 1)
    options = commandcompletions(draft)
    isempty(options) && return
    prefix = first(options)
    for option in Iterators.drop(options, 1)
        prefix = String([a for (a, b) in Iterators.takewhile(t -> t[1] == t[2], zip(prefix, option))])
    end
    suffix = length(options) == 1 && SLASHCOMMANDS[prefix] in COMMANDS_WITH_ARGUMENTS ? " " : ""
    Tachikoma.set_text!(model.input, prefix * suffix)
end

editkey!(model, key) = Tachikoma.handle_key!(model.input, Tachikoma.KeyEvent(key))
terminalaction!(model, ::Val{:newline}, event) = editkey!(model, :enter)
terminalaction!(model, ::Val{:left}, event) = editkey!(model, :left)
terminalaction!(model, ::Val{:right}, event) = editkey!(model, :right)
terminalaction!(model, ::Val{:line_start}, event) = model.hotkeys === nothing ? editkey!(model, :home) : scrollkey!(model, :home)
terminalaction!(model, ::Val{:line_end}, event) = model.hotkeys === nothing ? editkey!(model, :end_key) : scrollkey!(model, :end_key)

wordchar(char) = isletter(char) || isnumeric(char) || char == '_'
function wordboundary(line, col, direction)
    inbounds(column) = direction == -1 ? column > 0 : column < length(line)
    nextchar(column) = line[column + (direction == 1)]
    while inbounds(col) && !wordchar(nextchar(col))
        col += direction
    end
    while inbounds(col) && wordchar(nextchar(col))
        col += direction
    end
    col
end

cursorline(input) = input.lines[input.cursor_row]
terminalaction!(model, ::Val{:word_left}, event) = moveword!(model.input, -1)
terminalaction!(model, ::Val{:word_right}, event) = moveword!(model.input, 1)
moveword!(input, direction) = input.cursor_col = wordboundary(cursorline(input), input.cursor_col, direction)
terminalaction!(model, ::Val{:delete_word_left}, event) = deletedraft!(model.input, wordboundary(cursorline(model.input), model.input.cursor_col, -1))
terminalaction!(model, ::Val{:delete_word_right}, event) = deletedraft!(model.input, wordboundary(cursorline(model.input), model.input.cursor_col, 1))
terminalaction!(model, ::Val{:delete_to_start}, event) = deletedraft!(model.input, 0)
terminalaction!(model, ::Val{:delete_to_end}, event) = deletedraft!(model.input, length(cursorline(model.input)))

function deletedraft!(input, to)
    left, right = minmax(input.cursor_col, to)
    deleteat!(cursorline(input), (left + 1):right)
    input.cursor_col = left
end

function insertdraft!(input, draft)
    # Paste is inert even when it contains newlines, tabs or control bytes.
    clean = replace(draft, "\r\n" => "\n", '\r' => '\n', '\t' => "    ")
    lines = collect.(split(filter(c -> isvalid(c) && (!iscntrl(c) || c == '\n'), clean), '\n'; keepempty=true))
    line, row, col = cursorline(input), input.cursor_row, input.cursor_col
    tail = length(last(lines))
    prepend!(first(lines), line[1:col])
    append!(last(lines), line[(col + 1):end])
    splice!(input.lines, row:row, lines)
    input.cursor_row += length(lines) - 1
    input.cursor_col = length(lines) == 1 ? col + tail : tail
end

function switchsession!(model, shift)
    names = sort!(collect(keys(model.views)))
    length(names) > 1 || return
    model.selected = names[mod1(searchsortedfirst(names, model.selected) + shift, length(names))]
    viewport!(model.pointer, nothing)
    model.submit("/switch $(model.selected)")
end

function terminalaction!(model, ::Val{:submit}, event)
    draft = Tachikoma.text(model.input)
    isempty(strip(draft)) && return
    viewport!(model.pointer, nothing)
    if strip(draft) == "/dictate"
        startvoice!(model, :dictate)
    elseif strip(draft) == "/voice"
        startvoice!(model, :voice)
    elseif strip(draft) == "/hotkeys"
        terminalaction!(model, Val(:hotkeys), event)
    elseif strip(draft) == "/reset-ui"
        attach!(model, resetdisplay!(model))
    else
        attach!(model, terminalsubmit(model.submit, model, draft))
        push!(model.history, draft)
    end
    model.historyindex = length(model.history) + 1
    Tachikoma.clear!(model.input)
end

transcriptpane(model) = get!(() -> Tachikoma.ScrollPane(String[]), model.panes, model.selected)
activepane(model) = model.hotkeys === nothing ? transcriptpane(model) : model.hotkeys

terminalsubmit(callback, model, text) = callback(text)
terminalsettings(callback) = nothing

function submitdictated!(model, text)
    attach!(model, terminalprompt(model.submit, model, text))
    push!(model.history, text)
    model.historyindex = length(model.history) + 1
end
terminalprompt(callback, model, text) = callback(text)
function Tachikoma.view(model::Terminal, frame::Tachikoma.Frame)
    painted = decoratedterminal(drawterminalchat, model, frame)
    painted === nothing && viewport!(model.pointer, nothing)
    nothing
end

function queuestatus(snapshot)
    waiting = length(snapshot.pending) - 1
    waiting > 0 ? "$(snapshot.status) · $waiting queued" : snapshot.status
end

function drawterminalchat(model, frame, area)
    snapshot = model.views[model.selected]
    header, footer, separator = area.height > 3, area.height > 2, area.height > 1
    height = model.voice === nothing ? clamp(length(model.input.lines), 1, min(5, max(1, area.height - 4))) : 1
    parts = [Tachikoma.Fixed(Int(header)), Tachikoma.Fill(), Tachikoma.Fixed(Int(separator)), Tachikoma.Fixed(height), Tachikoma.Fixed(Int(footer))]
    title, transcript, divider, inputarea, foot = Tachikoma.split_layout(Tachikoma.Layout(Tachikoma.Vertical, parts), area)
    decoration = get(model.display.sessions, model.selected, nothing)
    themed = decoration !== nothing && decoration.theme !== nothing
    accent, muted = jfstyle(:user, themed), jfstyle(:muted, themed)
    names = join(sort!(string.(collect(setdiff(keys(model.views), (model.selected,))))), "   ")
    if header
        tags = isempty(names) ? "  ·  $(snapshot.session)" : "  ·  $(snapshot.session)   [$names]"
        Tachikoma.render(Tachikoma.StatusBar(left=[Tachikoma.Span("Julia Forever", accent), Tachikoma.Span(tags, muted)]), title, frame.buffer)
    end
    viewport = if model.hotkeys === nothing
        drawtranscript!(model, snapshot, decoration, transcript, frame)
    else
        Tachikoma.render(model.hotkeys, transcript, frame.buffer)
        nothing
    end
    status = decoration === nothing || isempty(decoration.notice) ? queuestatus(snapshot) : decoration.notice
    draft = Tachikoma.text(model.input)
    hints = join((name for name in commandcompletions(draft) if name != draft), "  ")
    label = isempty(hints) ? status : join(filter(!isempty, (status, hints)), "  ·  ")
    if separator && divider.width >= 4
        text = IOBuffer()
        cells = 0
        for char in terminaltext(label)
            isprint(char) || continue
            cells += textwidth(char)
            cells > divider.width - 4 && break
            print(text, char)
        end
        caption = String(take!(text))
        Tachikoma.render(Tachikoma.Separator(label=isempty(caption) ? caption : " $caption ", style=muted, label_style=muted), divider, frame.buffer)
    end
    if model.voice !== nothing
        drawvoice!(model.voice, frame.buffer, inputarea)
    elseif inputarea.width >= 2
        prompt = themed ? Tachikoma.tstyle(:primary) : Tachikoma.Style(fg=Tachikoma.ColorRGB(157, 220, 120))
        Tachikoma.set_string!(frame.buffer, inputarea.x, inputarea.y, "❯ ", prompt; max_x=Tachikoma.right(inputarea))
        inset = min(2, inputarea.width - 1)
        inputarea = Tachikoma.Rect(inputarea.x + inset, inputarea.y, inputarea.width - inset, inputarea.height)
    end
    if model.voice === nothing
        model.input.style = Tachikoma.tstyle(:text)
        model.input.cursor_style = Tachikoma.Style(; fg=Tachikoma.Color256(0), bg=accent.fg)
        Tachikoma.render(model.input, inputarea, frame.buffer)
    end
    if footer
        stats = terminalfooter(snapshot, terminalsettings(model.submit))
        mouse = model.terminal !== nothing && model.terminal.mouse_enabled
        selecting = selection(model.pointer.gesture) !== nothing
        shortcuts = bindinghints(model.bindings; mouse, selecting, width=max(0, foot.width - textwidth(stats) - 2))
        Tachikoma.render(Tachikoma.StatusBar(left=[Tachikoma.Span(stats, muted)], right=[Tachikoma.Span(shortcuts, muted)]), foot, frame.buffer)
    end
    viewport
end

function launchterminal(submit, initial=Session(:main); bindings=DEFAULTKEYBINDINGS, events=nothing, describe=nothing, activity_style=:grouped, mouse::Bool=true, on_terminal=nothing, tty_out=nothing, options...)
    model = Terminal(submit, initial; bindings, events, describe, activity_style)
    captured = Tachikoma.raw_capture_enabled()
    try
        Tachikoma.enable_raw_capture!()
        Tachikoma.app(model; default_bindings=false, tty_out, options..., on_terminal=t -> begin
            model.terminal = t
            print(t.io, TERMINAL_INPUT_ON)
            t.mouse_enabled == mouse || Tachikoma.toggle_mouse!(t)
            flush(t.io)
            on_terminal === nothing || on_terminal(t)
        end)
    finally
        captured || Tachikoma.disable_raw_capture!()
        terminal = model.terminal
        if terminal !== nothing
            try
                if isopen(terminal.io)
                    print(terminal.io, TERMINAL_INPUT_OFF)
                    flush(terminal.io)
                else
                    # Tachikoma has already closed its tty writer on unwind.
                    open(io -> print(io, TERMINAL_INPUT_OFF), something(tty_out, "/dev/tty"), "w")
                end
            catch error
                error isa Base.IOError || error isa SystemError || rethrow()
            end
        end
    end
end

terminalbuffer(snapshot; options...) = terminalbuffer(Terminal(Returns(nothing), snapshot); options...)

function terminalbuffer(model::Terminal; width=120, height=36)
    backend = Tachikoma.TestBackend(width, height)
    frame = Tachikoma.Frame(backend.buf, Tachikoma.Rect(1, 1, width, height), Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    Tachikoma.view(model, frame)
    backend
end

function renderterminal(path, snapshot; width=120, height=36)
    backend = terminalbuffer(snapshot; width, height)
    Tachikoma.export_svg(String(path), width, height, [copy(backend.buf.content)], [0.0]; cell_w=10, cell_h=20)
end

include("workspace.jl")
