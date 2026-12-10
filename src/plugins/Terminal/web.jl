mutable struct TerminalWeb{F}
    start::F
    task::Union{Nothing,Task}
    loopback::Union{Nothing,WebLink}
    remote::Union{Nothing,WebLink}
    opened::Bool
    buttons::Vector{Tuple{Tachikoma.Rect,Symbol}}
    pressed::Union{Nothing,Tuple{CellPoint,Symbol}}
end
TerminalWeb(start) = TerminalWeb(start, nothing, nothing, nothing, true, Tuple{Tachikoma.Rect,Symbol}[], nothing)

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

collapseweb!(::Nothing) = nothing
collapseweb!(ui::TerminalWeb) = (ui.opened = false; nothing)
resetweb!(::Nothing) = nothing
resetweb!(ui::TerminalWeb) = (empty!(ui.buttons); nothing)

webcommand!(model, ::Val, argument) = false
function webcommand!(model, ::Union{Val{:web},Val{:pair}}, argument)
    ui = model.web
    arg = strip(argument)
    if ui === nothing
        attach!(model, "Web access is disabled.")
    elseif isempty(arg)
        renew!(ui)
        ui.opened = true
    elseif arg == "copy"
        webaction!(model, ui, Val(:copy))
    else
        attach!(model, "Usage: /web [copy]")
    end
    true
end

function webbutton!(ui, buffer, area, label, style, action)
    line = Tachikoma.truncate_to_width(label, area.width)
    rect = Tachikoma.center(area, textwidth(line), 1)
    Tachikoma.set_string!(buffer, rect.x, rect.y, line, style, rect)
    push!(ui.buttons, (rect, action))
    nothing
end

webbadge!(::Nothing, frame, area, accent) = area
function webbadge!(ui::TerminalWeb, frame, area, accent)
    width = min(area.width, textwidth("Web ↗") + 2)
    webbutton!(ui, frame.buffer, Tachikoma.anchor(area, width, 1; h=:right), "Web ↗", accent, :toggle)
    Tachikoma.Rect(area.x, area.y, area.width - width, 1)
end

function drawweblink!(ui, buffer, area, link, accent, action)
    webbutton!(ui, buffer, area, link.label, restyle(accent; underline=true, hyperlink=link.url), action)
end

drawweb!(::Nothing, frame, area, accent, muted) = false
function drawweb!(ui::TerminalWeb, frame, area, accent, muted)
    loopback, remote = ui.loopback, ui.remote
    ui.opened && loopback !== nothing && area.height > 0 || return false
    rows = remote === nothing ? 1 : min(3, area.height)
    y = area.y + (area.height - rows) ÷ 2
    row(offset) = Tachikoma.Rect(area.x, y + offset, area.width, 1)
    drawweblink!(ui, frame.buffer, row(0), loopback, accent, :local)
    rows >= 2 && drawweblink!(ui, frame.buffer, row(1), remote, accent, :remote)
    rows == 3 && webbutton!(ui, frame.buffer, row(2), "Copy sign-in link", restyle(muted; underline=true), :copy)
    true
end

function webaction!(model, ui, ::Val{:toggle})
    ui.opened = !ui.opened
    ui.opened && renew!(ui)
    nothing
end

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

webmouse!(model, ::Nothing, event) = false
function webmouse!(model, ui::TerminalWeb, event)
    event.button === Tachikoma.mouse_left && !(event.shift || event.alt || event.ctrl) || return false
    index = findfirst(button -> contains(first(button), event.x, event.y), ui.buttons)
    target = index === nothing ? nothing : (point(event), last(ui.buttons[index]))
    if event.action === Tachikoma.mouse_press
        ui.pressed = target
        target !== nothing
    elseif event.action === Tachikoma.mouse_release && ui.pressed !== nothing
        pressed, ui.pressed = ui.pressed, nothing
        pressed === target && webaction!(model, ui, Val(last(pressed)))
        true
    else
        ui.pressed !== nothing
    end
end
