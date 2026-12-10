# Tachikoma doesn't expose bracketed paste or alternate-screen scroll mode.
const TERMINAL_INPUT_ON = "\e[?2004h\e[?1007s\e[?1007l"
const TERMINAL_INPUT_OFF = "\e[?2004l\e[?1007r"
const PASTE_START = codeunits("\e[200~")
const PASTE_END = codeunits("\e[201~")

function captureinput!(model, terminal)
    model.terminal = terminal
    model.rawcapture = Tachikoma.raw_capture_enabled()
    Tachikoma.enable_raw_capture!()
    print(terminal.io, TERMINAL_INPUT_ON)
    nothing
end

function startterminal!(model::Terminal, terminal)
    terminal.mouse_enabled == model.mouse || Tachikoma.toggle_mouse!(terminal)
    flush(terminal.io)
    forward!(model, model.events)
    nothing
end

function Tachikoma.init!(model::Terminal, terminal::Tachikoma.Terminal)
    captureinput!(model, terminal)
    startterminal!(model, terminal)
end

function restoreinput(terminal)
    if isopen(terminal.io)
        print(terminal.io, TERMINAL_INPUT_OFF)
        flush(terminal.io)
    elseif !terminal.external_size
        # Tachikoma closes its tty writer before cleanup! runs.
        open(io -> print(io, TERMINAL_INPUT_OFF), something(terminal.remote_tty_path, "/dev/tty"), "w")
    end
    nothing
end

function restoreinput!(model)
    terminal = model.terminal
    if terminal !== nothing
        model.terminal = nothing
        model.rawcapture || Tachikoma.disable_raw_capture!()
        try
            restoreinput(terminal)
        catch error
            error isa Base.IOError || error isa SystemError || rethrow()
        end
    end
    nothing
end

rawinput(::Nothing) = ()
rawinput(::Tachikoma.Terminal) = Tachikoma.last_event_raw()

function paste!(model, raw)
    if model.paste === nothing
        model.paste = IOBuffer()
        model.lastclear = 0
    elseif raw == PASTE_END
        draft = String(take!(model.paste))
        model.paste = nothing
        pasteinto!(model, model.picker, draft)
    else
        write(model.paste, raw)
    end
    nothing
end

pasteinto!(model, ::Nothing, draft) = model.input.focused && insertdraft!(model.input, draft)
pasteinto!(model, ::ThemePicker, draft) = nothing

# Some terminals never send key-up. Only an explicit CSI repeat, not
# Tachikoma's inference from missing releases, can suppress a shortcut.
function keyevent(event, raw)
    if !isempty(raw) && first(raw) == 0x1b
        sequence = String(copy(raw))
        key = terminalkey((event.key, event.char), sequence)
        action = event.action === Tachikoma.key_repeat && !occursin(r"\A\e\[[\d:]*;\d*:2[;A-Za-z~]", sequence) ? Tachikoma.key_press : event.action
        Tachikoma.KeyEvent(key..., action)
    elseif !isempty(raw) && event.action === Tachikoma.key_repeat
        Tachikoma.KeyEvent(event.key, event.char)
    else
        event
    end
end

function Tachikoma.update!(model::Terminal, event::Tachikoma.KeyEvent)
    input!(model.performance)
    if !model.quit
        raw = rawinput(model.terminal)
        if model.paste !== nothing || raw == PASTE_START
            paste!(model, raw)
        elseif event.action !== Tachikoma.key_release
            report = event.key in (:unknown, :f4) && acceptreport!(model.reports, model.terminal, raw)
            report || dispatchkey!(model, keyevent(event, raw))
        end
    end
    nothing
end

const PRESS_ACTIONS = (:clear, :submit, :hotkeys, :mouse, :tool_details, :dictate, :voice, :model, :complete)
const HELP_ACTIONS = (:cancel, :hotkeys, :history, :scroll, :top, :bottom, :line_start, :line_end, :clear, :mouse)

dispatchkey!(model, event) = dispatchkey!(model, model.picker, event)
dispatchkey!(model, picker::ThemePicker, event) = dispatchkey!(model, picker, event, Val(event.key))
dispatchkey!(model, picker::ThemePicker, event, ::Val) = Tachikoma.handle_key!(picker.list, event)
dispatchkey!(model, picker::ThemePicker, event, ::Val{:escape}) = picker!(model, nothing)
function dispatchkey!(model, picker::ThemePicker, event, key::Union{Val{:enter},Val{:tab},Val{:backtab}})
    event.action !== Tachikoma.key_repeat && applytheme!(model, pick(picker, key))
end

function dispatchkey!(model, ::Nothing, event)
    action = keycommand(event, model.bindings)
    if !(action in PRESS_ACTIONS && event.action === Tachikoma.key_repeat) && (action === :mouse || (!webkey!(model, model.web, event) && !voicekey!(model, action)))
        action === :clear || (model.lastclear = 0)
        if model.hotkeys === nothing || action in HELP_ACTIONS
            terminalaction!(model, Val(action), event)
        end
    end
    nothing
end

function Tachikoma.update!(model::Terminal, event::Tachikoma.MouseEvent)
    input!(model.performance)
    if !model.quit
        if model.paste !== nothing
            paste!(model, rawinput(model.terminal))
        elseif ismouse(model.terminal)
            dispatchmouse!(model, model.picker, event)
        end
    end
    nothing
end

dispatchmouse!(model, picker::ThemePicker, event) = selectmouse!(picker.list, event)
dispatchmouse!(model, ::Nothing, event) = webmouse!(model, model.web, event) || tabmouse!(model, event) || mouse!(model, model.pointer.pane, event)

ismouse(::Nothing) = true
ismouse(terminal::Tachikoma.Terminal) = terminal.mouse_enabled

function terminalaction!(model, ::Val{:mouse}, event)
    terminal = model.terminal
    if terminal !== nothing
        reset!(model.pointer)
        Tachikoma.toggle_mouse!(terminal)
    end
    nothing
end

keycommand(event::Tachikoma.KeyEvent, bindings=DEFAULTKEYBINDINGS) = keycommand((event.key, event.char), bindings)

# Tachikoma's KeyEvent drops modifiers on most navigation keys and Enter.
# Recover only chords we use from its per-event raw-byte capture. Default Ghostty
# encodes Option+Left/Right as the legacy Meta+B/F sequences even in Kitty mode.
function terminalkey(key::Tuple, raw::AbstractString)
    raw == "\eb" && return (:alt, 'b')
    raw == "\ef" && return (:alt, 'f')
    raw == "\ed" && return (:alt, 'd')
    raw in ("\e\x7f", "\e\x08") && return (:alt_backspace, '\0')
    startswith(raw, "\e[") || return key
    chord = match(r"^\e\[(\d+)(?::[\d:]*)?;(\d+)(?::[123])?(?:;([\d:]+))?([A-Za-z~])$", raw)
    chord === nothing && return key
    code, mod, text, final = chord.captures
    modifiers = something(tryparse(Int, mod), 1) - 1
    # Caps Lock and Num Lock may be included in the Kitty modifier field.
    modifiers &= 0x3f
    if (final == "u" && key[1] in (:enter, :kp_enter)) || (final == "~" && code == "27" && text == "13")
        modifiers == 1 && return (:shift_enter, '\0')
        # An unsupported modified Enter must never submit a prompt.
        modifiers != 0 && return (:unknown, '\0')
    end
    if modifiers == 2
        if final == "u" && text === nothing
            key[1] === :backspace && return (:alt_backspace, '\0')
            code == "98" && return (:alt, 'b')
            code == "102" && return (:alt, 'f')
            code == "100" && return (:alt, 'd')
        end
        key[1] === :delete && return (:alt_delete, '\0')
        key[1] === :pageup && return (:alt_pageup, '\0')
        key[1] === :pagedown && return (:alt_pagedown, '\0')
    end
    if modifiers in (2, 4)
        key[1] === :left && return (:alt, 'b')
        key[1] === :right && return (:alt, 'f')
    end
    if modifiers == 4
        key[1] === :home && return (:ctrl_home, '\0')
        key[1] === :end_key && return (:ctrl_end, '\0')
    elseif modifiers == 1 && key[1] === :tab
        return (:backtab, '\0')
    end
    key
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
    pane = activepane(model)
    offset = pane.offset
    Tachikoma.handle_key!(pane, event)
    pane.offset == offset || viewport!(model.pointer, nothing)
    nothing
end
terminalaction!(model, ::Val{:quit}, event) = model.quit = true
terminalaction!(model, ::Val{:next}, event) = switchsession!(model, 1)
terminalaction!(model, ::Val{:previous}, event) = switchsession!(model, -1)
terminalaction!(model, ::Val{:thinking}, event) = queuemodel!(model, Val(:thinking), "--next", "/thinking --next")

function terminalaction!(model, ::Val{:cancel}, event)
    if model.pointer.gesture !== nothing
        model.pointer.gesture = nothing
    else
        model.hotkeys === nothing ? attach!(model, terminalsubmit(model.submit, model, Val(:cancel), "", "/cancel")) : hotkeys!(model, nothing)
    end
end

function terminalaction!(model, ::Val{:clear}, event)
    if model.hotkeys !== nothing
        hotkeys!(model, nothing)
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

function hotkeys!(model, pane)
    reset!(model.pointer)
    model.hotkeys = pane
    model.input.focused = pane === nothing
    nothing
end

function terminalaction!(model, ::Val{:hotkeys}, event)
    pane = model.hotkeys === nothing ? Tachikoma.ScrollPane(bindinghelp(model.bindings); word_wrap=true, following=false, block=Tachikoma.Block(title="Hotkeys")) : nothing
    hotkeys!(model, pane)
end

terminalaction!(model, ::Val{:model}, event) = picker!(model, modelpicker(model))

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
    if isempty(draft)
        switchsession!(model, 1)
    elseif startswith(draft, '/') && !any(isspace, draft)
        picker!(model, commandpicker(draft))
    end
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

function insertdictation!(input, text)
    line, column = cursorline(input), input.cursor_col
    before = column > 0 && !isspace(line[column]) ? " " : ""
    after = column < length(line) && !isspace(line[column + 1]) ? " " : ""
    insertdraft!(input, before * text * after)
    nothing
end

function terminalaction!(model, ::Val{:submit}, event)
    draft = Tachikoma.text(model.input)
    text = strip(draft)
    isempty(text) && return
    viewport!(model.pointer, nothing)
    if text == "/hotkeys"
        terminalaction!(model, Val(:hotkeys), event)
    elseif text == "/reset-ui"
        attach!(model, resetdisplay!(model))
    elseif (parsed = terminalcommand(model.submit, draft)).name === :themes
        applytheme!(model, pick(palette(model), parsed.argument))
    elseif parsed.name === :settings && (settings = terminalsettings(model.submit)) !== nothing
        loadmodels!(model)
        picker!(model, SettingsPicker(settings, parsed.argument))
    elseif parsed.name in (:model, :fastmodel) && isempty(strip(parsed.argument))
        picker!(model, modelpicker(model, parsed.name === :model ? :model : :fast))
    elseif parsed.name in (:model, :fastmodel, :thinking, :fastthinking)
        queuemodel!(model, Val(parsed.name), parsed.argument, draft)
        push!(model.history, draft)
    elseif parsed.name === :agents && agenthost(model.submit) !== nothing
        picker!(model, AgentsPanel())
    elseif parsed.name === :voice
        terminalaction!(model, Val(:voice), event)
    elseif !webcommand!(model, Val(parsed.name), parsed.argument)
        attach!(model, terminalsubmit(model.submit, model, Val(parsed.name), parsed.argument, draft))
        push!(model.history, draft)
    end
    model.historyindex = length(model.history) + 1
    Tachikoma.clear!(model.input)
end
