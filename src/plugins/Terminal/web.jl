mutable struct TerminalWeb{F}
    start::F
    task::Union{Nothing,Task}
    loopback::Union{Nothing,WebLink}
    remote::Union{Nothing,WebLink}
    status::String
    opened::Bool
    focused::Bool
    buttons::Tuple{Tachikoma.Button{Tachikoma.BracketButton},Tachikoma.Button{Tachikoma.PlainButton}}
    pressed::Union{Nothing,Tuple{CellPoint,Int}}
end

function TerminalWeb(start)
    badge = Tachikoma.Button("Web ↗")
    url = Tachikoma.Button(""; button_style=Tachikoma.ButtonStyle(; decoration=Tachikoma.PlainButton()), flash_frames=0)
    TerminalWeb(start, nothing, nothing, nothing, "", true, false, (badge, url), nothing)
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

function link!(ui::TerminalWeb, ::Val{:remote}, publication::WebPublication)
    ui.remote === publication.link || (ui.pressed = nothing)
    ui.remote = publication.link
    ui.status = publication.status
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

function drawwebbutton!(button, area, buffer, normal, focused)
    button.button_style = Tachikoma.ButtonStyle(button.button_style.decoration, normal, focused)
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

weblink(ui::TerminalWeb) = ui.remote === nothing ? ui.loopback : ui.remote

drawweb!(::Nothing, frame, area, accent, muted) = false
function drawweb!(ui::TerminalWeb, frame, area, accent, muted)
    link = weblink(ui)
    ui.opened && link !== nothing && area.height > 0 || return false
    rows = min(2, area.height)
    y = area.y + (area.height - rows) ÷ 2
    button = ui.buttons[2]
    button.label = Tachikoma.truncate_to_width(link.label, area.width)
    button.focused = ui.focused
    normal = restyle(accent; underline=true, hyperlink=link.url)
    focused = restyle(normal; fg=Tachikoma.theme().bg, bg=accent.fg)
    drawwebbutton!(button, Tachikoma.Rect(area.x, y, area.width, 1), frame.buffer, normal, focused)
    if rows == 2 && !isempty(ui.status)
        line = Tachikoma.truncate_to_width(ui.status, area.width)
        row = Tachikoma.center(Tachikoma.Rect(area.x, y + 1, area.width, 1), textwidth(line), 1)
        Tachikoma.set_string!(frame.buffer, row.x, row.y, line, muted, row)
    end
    true
end

webaction!(model, ui, i::Int) = webaction!(model, ui, Val((:toggle, :open)[i]))
webaction!(model, ui, ::Val{:toggle}) = ui.opened ? collapseweb!(model, ui) : showweb!(model, ui)

function webaction!(model, ui, ::Val{:open})
    ui.remote === nothing || renew!(ui)
    openweb!(model, weblink(ui))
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
    elseif event.key in (:enter, :kp_enter) || (event.key === :char && event.char === ' ')
        button = ui.buttons[2]
        button.focused = true
        if event.action !== Tachikoma.key_repeat && button.last_area.width > 0 && Tachikoma.handle_key!(button, event.key === :kp_enter ? Tachikoma.KeyEvent(:enter) : event)
            webaction!(model, ui, Val(:open))
        end
    else
        focusweb!(model, ui, false)
        return false
    end
    true
end

webmouse!(model, ::Nothing, event) = false
function webmouse!(model, ui::TerminalWeb, event)
    if event.button !== Tachikoma.mouse_left || event.shift || event.alt || event.ctrl
        ui.pressed = nothing
        return false
    end
    if event.action === Tachikoma.mouse_press
        buttons = ui.opened ? ui.buttons : (first(ui.buttons),)
        index = findfirst(button -> Tachikoma.handle_mouse!(button, event), buttons)
        ui.pressed = index === nothing ? nothing : (point(event), index)
        index !== nothing
    elseif event.action === Tachikoma.mouse_release && ui.pressed !== nothing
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
