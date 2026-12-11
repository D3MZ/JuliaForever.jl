mutable struct TerminalWeb{F}
    start::F
    task::Union{Nothing,Task}
    loopback::Union{Nothing,WebLink}
    remote::Union{Nothing,WebLink}
    status::String
    button::Button{BracketButton}
    pressed::Union{Nothing,CellPoint}
    pending::Union{Nothing,Symbol}
end

TerminalWeb(start) = TerminalWeb(start, nothing, nothing, nothing, "", Button("Web ↗"), nothing, nothing)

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

function link!(model, ui::TerminalWeb, ::Val{:local}, link)
    ui.loopback = link
    pending, ui.pending = ui.pending, nothing
    openweb!(model, link, pending)
end

function link!(model, ui::TerminalWeb, ::Val{:remote}, publication::WebPublication)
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

resetweb!(::Nothing) = false
resetweb!(ui::TerminalWeb) = ui.button.last_area = Rect()

webcommand!(model, ::Val, argument) = false
function webcommand!(model, ::Union{Val{:web},Val{:pair}}, argument)
    ui = model.web
    arg = strip(argument)
    if ui === nothing
        attach!(model, "Web access is disabled.")
    elseif isempty(arg)
        openweb!(model, ui)
    elseif arg == "copy"
        copyweb!(model, ui)
    else
        attach!(model, "Usage: /web [copy]")
    end
    true
end

webbadge!(::Nothing, frame, area, accent) = area
function webbadge!(ui::TerminalWeb, frame, area, accent)
    badge = ui.button
    width = min(area.width ÷ 2, first(intrinsic_size(badge)))
    badge.button_style = ButtonStyle(badge.button_style.decoration, accent, accent)
    render(badge, anchor(area, width, 1; h=:right), frame.buffer)
    margin(area; right=width)
end

weburl(link::WebLink, session::Symbol) = string(HTTP.URI(HTTP.URI(link.url); query="session=$(HTTP.escapeuri(string(session)))"))
openweb!(model, ui::TerminalWeb) = openweb!(model, ui, ui.loopback)
openweb!(model, ui::TerminalWeb, ::Nothing) = ui.pending = model.selected
openweb!(model, ui::TerminalWeb, link::WebLink) = openweb!(model, link, model.selected)
openweb!(model, link::WebLink, ::Nothing) = model
openweb!(model, link::WebLink, session::Symbol) = activate!(model, weburl(link, session))

function copyweb!(model, ui)
    renew!(ui)
    remote, terminal = ui.remote, model.terminal
    if remote === nothing
        attach!(model, isempty(ui.status) ? "No HTTPS link available." : ui.status)
    else
        copied = terminal !== nothing && clipboard_copy!(terminal, weburl(remote, model.selected)) !== :none
        attach!(model, copied ? "HTTPS sign-in link copied." : "Clipboard unavailable.")
    end
end

webmouse!(model, ::Nothing, event) = false
function webmouse!(model, ui::TerminalWeb, event)
    if event.button !== mouse_left || event.shift || event.alt || event.ctrl
        ui.pressed = nothing
        false
    elseif event.action === mouse_press
        pressed = handle_mouse!(ui.button, event)
        ui.pressed = pressed ? point(event) : nothing
        pressed
    else
        origin, ui.pressed = ui.pressed, nothing
        if event.action === mouse_release && origin === point(event) && Tachikoma.contains(ui.button.last_area, event.x, event.y)
            openweb!(model, ui)
        end
        origin !== nothing
    end
end
