const TERMINAL_INPUT_ON = "\e[?2004h\e[?1007s\e[?1007l"
const TERMINAL_INPUT_OFF = "\e[?2004l\e[?1007r"
const PASTE_START = b"\e[200~"
const PASTE_END = b"\e[201~"

function captureinput!(model, terminal)
    model.terminal = terminal
    model.rawcapture = raw_capture_enabled()
    enable_raw_capture!()
    print(terminal.io, TERMINAL_INPUT_ON)
    model
end

function startterminal!(model, terminal)
    restoreturns!(model, agenthost(model.submit))
    terminal.mouse_enabled == model.mouse || toggle_mouse!(terminal)
    flush(terminal.io)
    forward!(model, model.events)
    model
end

function init!(model::Terminal, terminal::Tachikoma.Terminal)
    captureinput!(model, terminal)
    startterminal!(model, terminal)
end

function restoreinput(terminal)
    if isopen(terminal.io)
        print(terminal.io, TERMINAL_INPUT_OFF)
        flush(terminal.io)
    elseif !terminal.external_size

        open(io -> print(io, TERMINAL_INPUT_OFF), something(terminal.remote_tty_path, "/dev/tty"), "w")
    end
    terminal
end

function restoreinput!(model)
    terminal = model.terminal
    if terminal !== nothing
        model.terminal = nothing
        model.rawcapture || disable_raw_capture!()
        try
            restoreinput(terminal)
        catch error
            error isa Base.IOError || error isa SystemError || rethrow()
        end
    end
    model
end

rawinput(::Nothing) = ()
rawinput(::Tachikoma.Terminal) = last_event_raw()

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
    model
end

pasteinto!(model, ::Nothing, draft) = model.input.focused && insertdraft!(model.input, draft)
pasteinto!(model, ::ThemePicker, draft) = model

function keyevent(event, raw)
    if !isempty(raw) && first(raw) == 0x1b
        sequence = String(copy(raw))
        key = terminalkey((event.key, event.char), sequence)
        action = event.action === key_repeat && !occursin(r"\A\e\[[\d:]*;\d*:2[;A-Za-z~]", sequence) ? key_press : event.action
        KeyEvent(key..., action)
    elseif !isempty(raw) && event.action === key_repeat
        KeyEvent(event.key, event.char)
    else
        event
    end
end

function update!(model::Terminal, event::KeyEvent)
    input!(model.performance)
    if !model.quit
        raw = rawinput(model.terminal)
        if model.paste !== nothing || raw == PASTE_START
            paste!(model, raw)
        elseif event.action !== key_release
            report = event.key in (:unknown, :f4) && acceptreport!(model.reports, model.terminal, raw)
            report || dispatchkey!(model, keyevent(event, raw))
        end
    end
    model
end

const PRESS_ACTIONS = (:clear, :submit, :hotkeys, :mouse, :tool_details, :dictate, :voice, :model, :complete)
const HELP_ACTIONS = (:cancel, :hotkeys, :history, :scroll, :top, :bottom, :line_start, :line_end, :clear, :mouse)

dispatchkey!(model, event) = dispatchkey!(model, model.picker, event)
dispatchkey!(model, picker::ThemePicker, event) = dispatchkey!(model, picker, event, Val(event.key))
dispatchkey!(model, picker::ThemePicker, event, ::Val) = handle_key!(picker.list, event)
dispatchkey!(model, picker::ThemePicker, event, ::Val{:escape}) = picker!(model, nothing)
dispatchkey!(model, picker::ThemePicker, event, key::Union{Val{:enter},Val{:tab},Val{:backtab}}) = event.action !== key_repeat && applytheme!(model, pick(picker, key))

function dispatchkey!(model, ::Nothing, event)
    action = keycommand(event, model.bindings)
    if !(action in PRESS_ACTIONS && event.action === key_repeat) && (action === :mouse || !voicekey!(model, action))
        action === :clear || (model.lastclear = 0)
        if model.hotkeys === nothing || action in HELP_ACTIONS
            act!(model, Val(action), event)
        end
    end
    model
end

function update!(model::Terminal, event::MouseEvent)
    input!(model.performance)
    if !model.quit
        if model.paste !== nothing
            paste!(model, rawinput(model.terminal))
        elseif ismouse(model.terminal)
            dispatchmouse!(model, model.picker, event)
        end
    end
    model
end

dispatchmouse!(model, picker::ThemePicker, event) = selectmouse!(picker.list, event)
dispatchmouse!(model, ::Nothing, event) = webmouse!(model, model.web, event) || tabmouse!(model, event) || mouse!(model, model.pointer.pane, event)

ismouse(::Nothing) = true
ismouse(terminal::Tachikoma.Terminal) = terminal.mouse_enabled

function act!(model, ::Val{:mouse}, event)
    terminal = model.terminal
    if terminal !== nothing
        reset!(model.pointer)
        toggle_mouse!(terminal)
    end
    model
end

keycommand(event::KeyEvent, bindings=DEFAULTKEYBINDINGS) = keycommand((event.key, event.char), bindings)

const META_KEYS = Dict("\eb" => (:alt, 'b'), "\ef" => (:alt, 'f'), "\ed" => (:alt, 'd'), "\e\x7f" => (:alt_backspace, '\0'), "\e\x08" => (:alt_backspace, '\0'))
const ALT_KEYS = (backspace=:alt_backspace, delete=:alt_delete, pageup=:alt_pageup, pagedown=:alt_pagedown)
const CONTROL_KEYS = (home=:ctrl_home, end_key=:ctrl_end)

function terminalkey(key::Tuple, raw::AbstractString)
    get(META_KEYS, raw) do
        terminalkey(key, match(r"^\e\[(\d+)(?::[\d:]*)?;(\d+)(?::[123])?(?:;([\d:]+))?([A-Za-z~])$", raw))
    end
end

terminalkey(key, ::Nothing) = key
function terminalkey(key, chord::RegexMatch)
    code, modifier, text, final = chord.captures
    modifiers = (something(tryparse(Int, modifier), 1) - 1) & 0x3f
    enter = (final == "u" && key[1] in (:enter, :kp_enter)) || (final == "~" && code == "27" && text == "13")
    if enter && modifiers != 0
        (modifiers == 1 ? :shift_enter : :unknown, '\0')
    elseif modifiers == 2 && final == "u" && text === nothing && (key[1] === :backspace || code in ("98", "102", "100"))
        key[1] === :backspace ? (:alt_backspace, '\0') : (:alt, Char(parse(Int, code)))
    elseif modifiers == 2 && key[1] in (:delete, :pageup, :pagedown)
        (ALT_KEYS[key[1]], '\0')
    elseif modifiers in (2, 4) && key[1] in (:left, :right)
        (:alt, key[1] === :left ? 'b' : 'f')
    elseif modifiers == 4 && haskey(CONTROL_KEYS, key[1])
        (CONTROL_KEYS[key[1]], '\0')
    elseif modifiers == 1 && key[1] === :tab
        (:backtab, '\0')
    else
        key
    end
end

act!(model, ::Val{:dictate}, event) = startvoice!(model, :dictate)
act!(model, ::Val{:voice}, event) = startvoice!(model, :voice)
act!(model, ::Val{:tool_details}, event) = tooltoggle!(model, nothing)
act!(model, ::Val{:edit}, event) = handle_key!(model.input, event)
act!(model, ::Val{:scroll}, event) = scrollkey!(model, event)
act!(model, ::Val{:top}, event) = scrollkey!(model, :home)
act!(model, ::Val{:bottom}, event) = scrollkey!(model, :end_key)
scrollkey!(model, key::Symbol) = scrollkey!(model, KeyEvent(key))
function scrollkey!(model, event::KeyEvent)
    pane = activepane(model)
    offset = pane.offset
    handle_key!(pane, event)
    pane.offset == offset || viewport!(model.pointer, nothing)
    model
end
act!(model, ::Val{:quit}, event) = model.quit = true
act!(model, ::Val{:next}, event) = switchsession!(model, 1)
act!(model, ::Val{:previous}, event) = switchsession!(model, -1)
act!(model, ::Val{:thinking}, event) = queuemodel!(model, Val(:thinking), "--next", "/thinking --next")

function act!(model, ::Val{:cancel}, event)
    if model.pointer.gesture !== nothing
        model.pointer.gesture = nothing
    else
        model.hotkeys === nothing ? attach!(model, submit(model.submit, model, Val(:cancel), "", "/cancel")) : hotkeys!(model, nothing)
    end
    model
end

function act!(model, ::Val{:clear}, event)
    if model.hotkeys !== nothing
        hotkeys!(model, nothing)
    elseif !iszero(model.lastclear) && time_ns() - model.lastclear < 500_000_000
        model.quit = true
    else
        clear!(model.input)
        model.historyindex = length(model.history) + 1
        model.lastclear = time_ns()
    end
end

act!(model, ::Val{:exit}, event) = isempty(text(model.input)) ? (model.quit = true) : editkey!(model, :delete)

function hotkeys!(model, pane)
    reset!(model.pointer)
    model.hotkeys = pane
    model.input.focused = pane === nothing
    model
end

function act!(model, ::Val{:hotkeys}, event)
    pane = model.hotkeys === nothing ? ScrollPane(bindinghelp(model.bindings); word_wrap=true, following=false, block=Block(title="Hotkeys")) : nothing
    hotkeys!(model, pane)
end

act!(model, ::Val{:model}, event) = picker!(model, modelpicker(model))

function act!(model, ::Val{:copy}, event)
    terminal = model.terminal
    range = selection(model.pointer.gesture)
    selected = range !== nothing && terminal !== nothing
    text = selected ? selectiontext(previous_buf(terminal), model.pointer.viewport.area, range) : get(model.views[model.selected], :lastreply, "")
    message = selected ? "selected text" : "last assistant reply"
    if isempty(text)
        attach!(model, "No $message to copy.")
    else
        available = terminal !== nothing && clipboard_copy!(terminal, text) !== :none
        attach!(model, available ? "Copied $message." : "Clipboard unavailable.")
    end
end

act!(model, ::Val{:history}, event) = model.hotkeys === nothing ? historykey!(model, event) : scrollkey!(model, event.key)

function historykey!(model, event)
    input = model.input
    up = event.key === :up
    if up ? input.cursor_row > 1 : input.cursor_row < length(input.lines)
        handle_key!(input, event)
    else
        endindex = length(model.history) + 1
        index = clamp(model.historyindex + (up ? -1 : 1), 1, endindex)
        if index != model.historyindex
            model.historyindex == endindex && (model.unsent = text(input))
            model.historyindex = index
            set_text!(input, index == endindex ? model.unsent : model.history[index])
            up && (input.cursor_row = 1; input.cursor_col = length(first(input.lines)))
        end
    end
    model
end

function act!(model, ::Val{:complete}, event)
    draft = Tachikoma.text(model.input)
    if isempty(draft) && !isempty(model.requests.answer)
        set_text!(model.input, model.requests.answer)
    elseif isempty(draft)
        switchsession!(model, 1)
    elseif startswith(draft, '/') && !any(isspace, draft)
        picker!(model, commandpicker(draft))
    end
    model
end

editkey!(model, key) = handle_key!(model.input, KeyEvent(key))
act!(model, ::Val{:newline}, event) = editkey!(model, :enter)
act!(model, ::Val{:left}, event) = editkey!(model, :left)
act!(model, ::Val{:right}, event) = editkey!(model, :right)
act!(model, ::Val{:line_start}, event) = model.hotkeys === nothing ? editkey!(model, :home) : scrollkey!(model, :home)
act!(model, ::Val{:line_end}, event) = model.hotkeys === nothing ? editkey!(model, :end_key) : scrollkey!(model, :end_key)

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
act!(model, ::Val{:word_left}, event) = moveword!(model.input, -1)
act!(model, ::Val{:word_right}, event) = moveword!(model.input, 1)
moveword!(input, direction) = input.cursor_col = wordboundary(cursorline(input), input.cursor_col, direction)
act!(model, ::Val{:delete_word_left}, event) = deletedraft!(model.input, wordboundary(cursorline(model.input), model.input.cursor_col, -1))
act!(model, ::Val{:delete_word_right}, event) = deletedraft!(model.input, wordboundary(cursorline(model.input), model.input.cursor_col, 1))
act!(model, ::Val{:delete_to_start}, event) = deletedraft!(model.input, 0)
act!(model, ::Val{:delete_to_end}, event) = deletedraft!(model.input, length(cursorline(model.input)))

function deletedraft!(input, to)
    left, right = minmax(input.cursor_col, to)
    deleteat!(cursorline(input), (left + 1):right)
    input.cursor_col = left
end

function insertdraft!(input, draft)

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
    input
end

function act!(model, ::Val{:submit}, event)
    draft = Tachikoma.text(model.input)
    text = strip(draft)
    isempty(text) || submitdraft!(model, event, draft, text)
    model
end

function submitdraft!(model, event, draft, text)
    viewport!(model.pointer, nothing)
    if text == "/hotkeys"
        act!(model, Val(:hotkeys), event)
    elseif text == "/reset-ui"
        attach!(model, resetdisplay!(model))
    elseif (parsed = parsecommand(model.submit, draft)).name === :themes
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
    elseif parsed.name in (:questions, :schedules, :connections, :devices) && isempty(strip(parsed.argument))
        review!(model, parsed.name, draft)
    elseif parsed.name === :voice
        act!(model, Val(:voice), event)
    elseif !webcommand!(model, Val(parsed.name), parsed.argument)
        send!(model, model.submit, Val(parsed.name), parsed.argument, draft)
        parsed.name === :answer || push!(model.history, draft)
    end
    model.historyindex = length(model.history) + 1
    clear!(model.input)
    model
end
