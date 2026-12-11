mutable struct TerminalWeb{F}
    start::F
    task::Union{Nothing,Task}
    loopback::Union{Nothing,WebLink}
    remote::Union{Nothing,WebLink}
    status::String
    opened::Bool
    focused::Bool
    buttons::Tuple{Button{BracketButton},Button{PlainButton}}
    pressed::Union{Nothing,Tuple{CellPoint,Int}}
end

function TerminalWeb(start)
    badge = Button("Web ↗")
    url = Button(""; button_style=ButtonStyle(; decoration=PlainButton()), flash_frames=0)
    TerminalWeb(start, nothing, nothing, nothing, "", true, false, (badge, url), nothing)
end

startweb!(::Nothing, model) = model
function startweb!(ui::TerminalWeb, model)
    if ui.task === nothing
        session = model.selected
        announce = (kind, link) -> queue!(model, Notice(session, :web, :web_link, (kind, link)))
        ui.task = Threads.@spawn ui.start(announce)
    end
    ui
end

stopweb!(::Nothing) = false
function stopweb!(ui::TerminalWeb)
    ui.task === nothing || stopweb(fetch(ui.task))
    ui
end

function link!(ui::TerminalWeb, ::Val{:local}, link)
    ui.loopback = link
    ui
end

function link!(ui::TerminalWeb, ::Val{:remote}, publication::WebPublication)
    ui.remote === publication.link || (ui.pressed = nothing)
    ui.remote = publication.link
    ui.status = publication.status
    ui
end

function renew!(ui)
    if ui.task !== nothing && istaskdone(ui.task)
        server = fetch(ui.task)
        issue!(server)
        ui.remote = weblink(server)
    end
    ui
end

focusweb!(model, ::Nothing, focused) = model
function focusweb!(model, ui::TerminalWeb, focused)
    ui.focused = focused
    model.input.focused = !focused && model.picker === nothing && model.hotkeys === nothing && model.voice === nothing
    ui.pressed = nothing
    ui
end

collapseweb!(model, ::Nothing) = model
function collapseweb!(model, ui::TerminalWeb)
    ui.opened = false
    focusweb!(model, ui, false)
end

resetweb!(::Nothing) = false
function resetweb!(ui::TerminalWeb)
    for button in ui.buttons
        button.last_area = Rect()
    end
    ui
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

function drawwebbutton!(button, area, buffer, normal, focused)
    button.button_style = ButtonStyle(button.button_style.decoration, normal, focused)
    render(button, area, buffer)
end

webbadge!(::Nothing, frame, area, accent) = area
function webbadge!(ui::TerminalWeb, frame, area, accent)
    badge = first(ui.buttons)
    badge.focused = ui.focused
    width = min(area.width ÷ 2, first(intrinsic_size(badge)))
    drawwebbutton!(badge, anchor(area, width, 1; h=:right), frame.buffer, accent, tstyle(:primary; bold=true))
    margin(area; right=width)
end

weblink(ui::TerminalWeb) = ui.remote === nothing ? ui.loopback : ui.remote

drawweb!(::Nothing, frame, area, accent, muted) = false
function drawweb!(ui::TerminalWeb, frame, area, accent, muted)
    link = weblink(ui)
    ui.opened && link !== nothing && area.height > 0 && drawweblink!(ui, link, frame, area, accent, muted)
end

function drawweblink!(ui, link, frame, area, accent, muted)
    rows = min(2, area.height)
    y = area.y + (area.height - rows) ÷ 2
    button = ui.buttons[2]
    button.label = truncate_to_width(link.label, area.width)
    button.focused = ui.focused
    normal = restyle(accent; underline=true, hyperlink=link.url)
    focused = restyle(normal; fg=theme().bg, bg=accent.fg)
    drawwebbutton!(button, Rect(area.x, y, area.width, 1), frame.buffer, normal, focused)
    if rows == 2 && !isempty(ui.status)
        line = truncate_to_width(ui.status, area.width)
        row = center(Rect(area.x, y + 1, area.width, 1), textwidth(line), 1)
        set_string!(frame.buffer, row.x, row.y, line, muted, row)
    end
    true
end

webaction!(model, ui, i::Int) = webaction!(model, ui, Val((:toggle, :open)[i]))
webaction!(model, ui, ::Val{:toggle}) = ui.opened ? collapseweb!(model, ui) : showweb!(model, ui)

function webaction!(model, ui, ::Val{:open})
    ui.remote === nothing || renew!(ui)
    openweb!(model, weblink(ui))
end
openweb!(model, ::Nothing) = model
openweb!(model, link::WebLink) = activate!(model, link.url)

function webaction!(model, ui, ::Val{:copy})
    renew!(ui)
    remote, terminal = ui.remote, model.terminal
    if remote === nothing
        attach!(model, "No HTTPS link available.")
    else
        copied = terminal !== nothing && clipboard_copy!(terminal, remote.url) !== :none
        attach!(model, copied ? "HTTPS sign-in link copied." : "Use your terminal’s link menu to copy the HTTPS link.")
    end
    model
end

webkey!(model, ::Nothing, event) = false
webkey!(model, ui::TerminalWeb, event) = ui.focused && webkeyfocused!(model, ui, event)
function webkeyfocused!(model, ui, event)
    if event.key in (:escape, :ctrl_c)
        collapseweb!(model, ui)
        true
    elseif event.key in (:enter, :kp_enter) || (event.key === :char && event.char === ' ')
        button = ui.buttons[2]
        button.focused = true
        if event.action !== key_repeat && button.last_area.width > 0 && handle_key!(button, event.key === :kp_enter ? KeyEvent(:enter) : event)
            webaction!(model, ui, Val(:open))
        end
        true
    else
        focusweb!(model, ui, false)
        false
    end
end

webmouse!(model, ::Nothing, event) = false
function webmouse!(model, ui::TerminalWeb, event)
    if event.button !== mouse_left || event.shift || event.alt || event.ctrl
        ui.pressed = nothing
        false
    elseif event.action === mouse_press
        buttons = ui.opened ? ui.buttons : (first(ui.buttons),)
        index = findfirst(button -> handle_mouse!(button, event), buttons)
        ui.pressed = index === nothing ? nothing : (point(event), index)
        index !== nothing
    elseif event.action === mouse_release && ui.pressed !== nothing
        (origin, index), ui.pressed = ui.pressed, nothing
        button = ui.buttons[index]
        if origin === point(event) && Tachikoma.contains(button.last_area, event.x, event.y)
            index == 2 && focusweb!(model, ui, true)
            webaction!(model, ui, index)
        end
        true
    else
        pressed = ui.pressed !== nothing
        ui.pressed = nothing
        pressed
    end
end
