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
        restoreinput(terminal)
    end
    model
end

rawinput(::Nothing) = ()
rawinput(::Tachikoma.Terminal) = last_event_raw()

# Consume just the buffered literal bytes. Leave escape sequences (including
# the closing delimiter) and following keystrokes to Tachikoma's event reader.
function paste!(buffer::IOBuffer, input::IO)
    mark(input)
    chunk = read(input, bytesavailable(input))
    reset(input)
    stop = something(findfirst(==(first(PASTE_END)), chunk), length(chunk) + 1)
    count = readbytes!(input, chunk, stop - 1)
    write(buffer, @view chunk[1:count])
end

function paste!(model::Terminal, raw)
    if raw == PASTE_END
        draft = String(take!(model.paste))
        model.paste = nothing
        pasteinto!(model, model.picker, draft)
    else
        if model.paste === nothing
            model.paste = IOBuffer()
            model.lastclear = 0
        else
            write(model.paste, raw)
        end
        paste!(model.paste, Tachikoma._input_io())
    end
    model
end

pasteinto!(model, ::Nothing, draft) = model.input.focused && insertdraft!(model, draft)
pasteinto!(model, ::ThemePicker, draft) = model

function keyevent(event, raw)
    if isempty(raw)
        event
    elseif first(raw) == 0x1b
        sequence = String(copy(raw))
        key = terminalkey((event.key, event.char), sequence)
        action = event.action === key_repeat && !occursin(r"\A\e\[[\d:]*;\d*:2[;A-Za-z~]", sequence) ? key_press : event.action
        KeyEvent(key..., action)
    elseif event.action === key_repeat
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
function dispatchkey!(model, ::Nothing, event)
    action = keycommand(event, model.bindings)
    if !(action in PRESS_ACTIONS && event.action === key_repeat) && (action === :mouse || !voicekey!(model, model.voice, action))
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
    modifiers = (parse(Int, modifier) - 1) & 0x3f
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
    elseif modifiers == 1 && key[1] in (:left, :right, :up, :down, :home, :end_key)
        (Symbol("shift_", key[1]), '\0')
    elseif modifiers == 1 && key[1] === :tab
        (:backtab, '\0')
    else
        key
    end
end

act!(model, ::Val{:dictate}, event) = startvoice!(model, :dictate)
act!(model, ::Val{:voice}, event) = startvoice!(model, :voice)
act!(model, ::Val{:tool_details}, event) = tooltoggle!(model, nothing)
act!(model, ::Val{:edit}, event) = editkey!(model, event)
act!(model, ::Val{:scroll}, event) = scrollkey!(model, event)
act!(model, ::Val{:top}, event) = scrollkey!(model, :home)
act!(model, ::Val{:bottom}, event) = scrollkey!(model, :end_key)
scrollkey!(model, key::Symbol) = scrollkey!(model, KeyEvent(key))
function scrollkey!(model, event::KeyEvent)
    pane = activepane(model)
    offset = pane.offset
    handle_key!(pane, event)
    if model.hotkeys === nothing && (pane.offset == offset || event.key in (:home, :end_key))
        turnpage!(model, event.key)
    end
    pane.offset == offset || viewport!(model.pointer, nothing)
    model
end
act!(model, ::Val{:quit}, event) = model.quit = true
act!(model, ::Val{:next}, event) = switchsession!(model, 1)
act!(model, ::Val{:previous}, event) = switchsession!(model, -1)
act!(model, ::Val{:thinking}, event) = queuemodel!(model, Val(:thinking), "--next", "/thinking --next")

function act!(model, ::Val{:cancel}, event)
    if isselected(writer(model))
        point!(writer(model), writer(model).caret)
    elseif commanding(model)
        clear!(model.input)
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
        commanding(model) ? clear!(model.input) : clearpassage!(writer(model))
        model.lastclear = time_ns()
    end
end

act!(model, ::Val{:exit}, event) = !commanding(model) && isempty(excerpt(writer(model)).text) ? (model.quit = true) : editkey!(model, :delete)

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

act!(model, ::Val{:model}, event) = pickmodel!(model, :model)

function act!(model, ::Val{:copy}, event)
    author = writer(model)
    if isselected(author)
        copytext!(model, selectiontext(author), "selected text")
    else
        copytext!(model, model.views[model.selected].lastreply, "last assistant reply")
    end
end

function copytext!(model, text, label)
    if !isempty(text) && clipboard_copy!(model.terminal, text) !== :none
        attach!(model, "Copied $label.")
    end
end

act!(model, ::Val{:history}, event) = model.hotkeys === nothing ? editkey!(model, event) : scrollkey!(model, event.key)

function act!(model, ::Val{:complete}, event)
    draft = Tachikoma.text(model.input)
    if isempty(draft)
        switchsession!(model, 1)
    elseif startswith(draft, '/') && !any(isspace, draft)
        picker!(model, commandpicker(draft))
    end
    model
end

include("editing.jl")
act!(model, ::Val{:newline}, event) = editkey!(model, :enter)
act!(model, ::Val{:left}, event) = editkey!(model, :left)
act!(model, ::Val{:right}, event) = editkey!(model, :right)
act!(model, ::Val{:line_start}, event) = model.hotkeys === nothing ? editkey!(model, :home) : scrollkey!(model, :home)
act!(model, ::Val{:line_end}, event) = model.hotkeys === nothing ? editkey!(model, :end_key) : scrollkey!(model, :end_key)

function act!(model, ::Val{:submit}, event)
    draft = commanding(model) ? Tachikoma.text(model.input) : excerpt(writer(model)).text
    text = strip(draft)
    if !isempty(text)
        parsed = parsecommand(model.submit, draft)
        if parsed.name === :submit && needslogin(model)
            signin!(model, Val(:login))
        else
            submitdraft!(model, event, draft, text, parsed)
        end
    end
    model
end

function submitdraft!(model, event, draft, text, parsed)
    viewport!(model.pointer, nothing)
    if text == "/hotkeys"
        act!(model, Val(:hotkeys), event)
    elseif text == "/reset-ui"
        attach!(model, resetdisplay!(model))
    elseif parsed.name === :themes
        applytheme!(model, pick(palette(model), parsed.argument))
    elseif parsed.name in (:login, :logout) && agenthost(model.submit) !== nothing
        signin!(model, Val(parsed.name), parsed.argument)
    elseif parsed.name === :settings && (settings = terminalsettings(model.submit)) !== nothing
        needslogin(model) || loadmodels!(model)
        picker!(model, SettingsPicker(settings, parsed.argument))
    elseif parsed.name in (:model, :fastmodel) && isempty(strip(parsed.argument))
        pickmodel!(model, parsed.name === :model ? :model : :fast)
    elseif parsed.name in (:model, :fastmodel, :thinking, :fastthinking)
        queuemodel!(model, Val(parsed.name), parsed.argument, draft)
    elseif parsed.name === :agents && agenthost(model.submit) !== nothing
        picker!(model, AgentsPanel())
    elseif parsed.name in (:schedules, :connections, :devices, :repairs) && isempty(strip(parsed.argument))
        review!(model, parsed.name, draft)
    elseif parsed.name === :voice
        act!(model, Val(:voice), event)
    elseif !webcommand!(model, Val(parsed.name), parsed.argument)
        parsed.name === :submit && commanding(model) && replace!(writer(model), draft)
        send!(model, model.submit, Val(parsed.name), parsed.argument, draft)
    end
    clear!(model.input)
    model
end
