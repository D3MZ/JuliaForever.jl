mutable struct TerminalWeb{F}
    start::F
    task::Union{Nothing,Task}
    loopback::Union{Nothing,WebLink}
    remote::Union{Nothing,WebLink}
    opened::Bool
    focused::Bool
    buttons::NTuple{4,Tachikoma.Button{Tachikoma.BracketButton}}
    focus::Tachikoma.FocusRing
    pressed::Union{Nothing,Tuple{CellPoint,Int}}
end

function TerminalWeb(start)
    buttons = map(Tachikoma.Button, ("Web ↗", "", "", "Copy HTTPS link"))
    TerminalWeb(start, nothing, nothing, nothing, true, false, buttons, Tachikoma.FocusRing(collect(buttons[2:end])), nothing)
end

startweb!(::Nothing, model) = nothing
function startweb!(ui::TerminalWeb, model)
    if ui.task === nothing
        session = model.selected
        announce = (kind, link) -> queue!(model, Notice(session, :web, :web_link, (kind, link)))
        ui.task = Threads.@spawn ui.start(announce)
    end
    nothing
end

stopweb!(::Nothing) = nothing
function stopweb!(ui::TerminalWeb)
    ui.task === nothing || stopweb(fetch(ui.task))
    nothing
end

function link!(ui::TerminalWeb, ::Val{:local}, link)
    ui.loopback = link
    nothing
end

function link!(ui::TerminalWeb, ::Val{:remote}, link)
    ui.remote = link
    nothing
end

function renew!(ui::TerminalWeb)
    if ui.task !== nothing && istaskdone(ui.task)
        server = fetch(ui.task)
        issue!(server)
        ui.remote = weblink(server)
    end
    nothing
end

focusweb!(model, ::Nothing, focused) = nothing
function focusweb!(model, ui::TerminalWeb, focused)
    ui.focused = focused
    model.input.focused = !focused && model.picker === nothing && model.hotkeys === nothing && model.voice === nothing
    ui.pressed = nothing
end

collapseweb!(model, ::Nothing) = nothing
function collapseweb!(model, ui::TerminalWeb)
    ui.opened = false
    focusweb!(model, ui, false)
end

resetweb!(::Nothing) = nothing
function resetweb!(ui::TerminalWeb)
    for button in ui.buttons
        button.last_area = Tachikoma.Rect()
    end
    nothing
end

webcommand!(model, ::Val, argument) = false
function webcommand!(model, ::Union{Val{:web},Val{:pair}}, argument)
    ui = model.web
    arg = strip(argument)
    if ui === nothing
        attach!(model, "Web access is disabled.")
    elseif isempty(arg)
        showweb!(model, ui)
    elseif arg == "copy"
        webaction!(model, ui, Val(:copy))
    else
        attach!(model, "Usage: /web [copy]")
    end
    true
end

function showweb!(model, ui)
    renew!(ui)
    ui.opened = true
    focusweb!(model, ui, true)
end

function drawwebbutton!(button, area, buffer, normal, focused; link="")
    button.button_style = Tachikoma.ButtonStyle(; normal=restyle(normal; hyperlink=link), focused=restyle(focused; hyperlink=link))
    Tachikoma.render(button, area, buffer)
end

webbadge!(::Nothing, frame, area, accent) = area
function webbadge!(ui::TerminalWeb, frame, area, accent)
    badge = first(ui.buttons)
    badge.focused = ui.focused
    width = min(area.width ÷ 2, first(Tachikoma.intrinsic_size(badge)))
    drawwebbutton!(badge, Tachikoma.anchor(area, width, 1; h=:right), frame.buffer, accent, Tachikoma.tstyle(:primary; bold=true))
    Tachikoma.margin(area; right=width)
end

function drawweblink!(button, area, buffer, link, normal, focused)
    button.label = link.label
    drawwebbutton!(button, area, buffer, normal, focused; link=link.url)
end

drawweb!(::Nothing, frame, area, accent, muted) = false
function drawweb!(ui::TerminalWeb, frame, area, accent, muted)
    loopback, remote = ui.loopback, ui.remote
    ui.opened && loopback !== nothing && area.height > 0 || return false
    rows = min(remote === nothing ? 1 : 3, area.height)
    hint = ui.focused ? "Tab Move   Enter Activate   Esc Close" : "/web Focus links"
    y = area.y + (area.height - rows - Int(area.height > rows)) ÷ 2
    row(offset) = Tachikoma.Rect(area.x, y + offset, area.width, 1)
    resize!(ui.focus.items, rows)
    ui.focus.active = clamp(ui.focus.active, 1, rows)
    for i in 1:rows
        button = ui.buttons[i + 1]
        ui.focus.items[i] = button
        button.focused = ui.focused && i == ui.focus.active
    end
    _, localbutton, remotebutton, copybutton = ui.buttons
    focused = Tachikoma.Style(; fg=Tachikoma.theme().bg, bg=accent.fg, bold=true)
    drawweblink!(localbutton, row(0), frame.buffer, loopback, accent, focused)
    rows >= 2 && drawweblink!(remotebutton, row(1), frame.buffer, remote, accent, focused)
    rows == 3 && drawwebbutton!(copybutton, row(2), frame.buffer, muted, focused)
    if area.height > rows
        footer = Tachikoma.center(row(rows), textwidth(hint), 1)
        Tachikoma.render(Tachikoma.Paragraph(hint; style=muted), footer, frame.buffer)
    end
    true
end

webaction!(model, ui, i::Int) = webaction!(model, ui, Val((:toggle, :local, :remote, :copy)[i]))
webaction!(model, ui, ::Val{:toggle}) = ui.opened ? collapseweb!(model, ui) : showweb!(model, ui)

webaction!(model, ui, ::Val{:local}) = openweb!(model, ui.loopback)
function webaction!(model, ui, ::Val{:remote})
    renew!(ui)
    openweb!(model, ui.remote)
end
openweb!(model, ::Nothing) = nothing
openweb!(model, link::WebLink) = activate!(model, link.url)

function webaction!(model, ui, ::Val{:copy})
    renew!(ui)
    remote, terminal = ui.remote, model.terminal
    if remote === nothing
        attach!(model, "No HTTPS link available.")
    else
        copied = terminal !== nothing && Tachikoma.clipboard_copy!(terminal, remote.url) !== :none
        attach!(model, copied ? "HTTPS sign-in link copied." : "Use your terminal’s link menu to copy the HTTPS link.")
    end
    nothing
end

webkey!(model, ::Nothing, event) = false
function webkey!(model, ui::TerminalWeb, event)
    ui.focused || return false
    if event.key in (:escape, :ctrl_c)
        collapseweb!(model, ui)
    elseif event.key in (:tab, :backtab) && ui.buttons[2].last_area.width > 0
        Tachikoma.handle_key!(ui.focus, event)
    elseif event.key in (:enter, :kp_enter) || (event.key === :char && event.char === ' ')
        button = Tachikoma.current(ui.focus)::Tachikoma.Button{Tachikoma.BracketButton}
        button.focused = true
        if event.action !== Tachikoma.key_repeat && button.last_area.width > 0 && Tachikoma.handle_key!(button, event.key === :kp_enter ? Tachikoma.KeyEvent(:enter) : event)
            webaction!(model, ui, ui.focus.active + 1)
        end
    else
        focusweb!(model, ui, false)
        return false
    end
    true
end

function webhit!(ui, event)
    click = press(event)
    findfirst(button -> Tachikoma.handle_mouse!(button, click), ui.opened ? ui.buttons : (first(ui.buttons),))
end

webmouse!(model, ::Nothing, event) = false
function webmouse!(model, ui::TerminalWeb, event)
    if event.button !== Tachikoma.mouse_left || event.shift || event.alt || event.ctrl
        ui.pressed = nothing
        return false
    end
    if event.action === Tachikoma.mouse_press
        index = webhit!(ui, event)
        ui.pressed = index === nothing ? nothing : (point(event), index)
        index !== nothing
    elseif event.action === Tachikoma.mouse_release && ui.pressed !== nothing
        (origin, index), ui.pressed = ui.pressed, nothing
        if origin === point(event) && webhit!(ui, event) === index
            if index > 1
                ui.focus.active = index - 1
                focusweb!(model, ui, true)
            end
            webaction!(model, ui, index)
        end
        true
    else
        pressed = ui.pressed !== nothing
        ui.pressed = nothing
        pressed
    end
end
