struct PairControl
    id::Int
    control::Bool
end

struct PairButton
    rect::Tachikoma.Rect
    action::Union{String,Val{:avatar},Val{:certificate},PairControl}
end

mutable struct TerminalPairing{H,P}
    host::H
    pair::P
    stop::Base.Event
    task::Union{Nothing,Task}
    view::PairView
    opened::Bool
    certificate::Union{Nothing,String}
    buttons::Vector{PairButton}
    pressed::Union{Nothing,Tuple{Tuple{Int,Int},PairButton}}
    badges::String
end

function trustcertificate(settings)
    path = abspath(expanduser(settings.trust_certificate))
    isfile(path) && !Base.Filesystem.samefile(path, settings.certificate) ? path : nothing
end

function TerminalPairing(host, settings)
    changed = session -> publishhost(host, Notice(session, :pairing, :presence, nothing))
    TerminalPairing(host, Pairing(settings, changed), Base.Event(), nothing, PairView(), true, trustcertificate(settings), PairButton[], nothing, "◉")
end

function servepairing(ui, session)
    pair = ui.pair
    settings = pair.settings
    server = serveweb(ui.host; host="127.0.0.1", port=0, pairing=pair, read_header_timeout=settings.connect_seconds, read_timeout=settings.presence_seconds)
    gateway = nothing
    try
        gateway = pairgateway(pair, session, HTTP.port(server))
        if gateway !== nothing
            watchgateway(pair, session, gateway)
            invite!(pair, lock(state -> something(state.terminal, session), pair.state))
            wait(ui.stop)
        end
    finally
        gateway === nothing || close(gateway)
        HTTP.forceclose(server)
        lock(pair.state) do state
            state.expiry === nothing || close(state.expiry)
        end
    end
    nothing
end

function watchgateway(pair, session, gateway::PairGateway)
    Threads.@spawn begin
        wait(gateway.process)
        unpair!(pair, session, "The HTTPS gateway stopped")
    end
    nothing
end

startpair!(::Nothing, session) = nothing
function startpair!(ui::TerminalPairing, session)
    if ui.task === nothing
        viewpair!(ui.pair, session)
        ui.task = Threads.@spawn servepairing(ui, session)
    end
    nothing
end

stoppair!(::Nothing) = nothing
function stoppair!(ui::TerminalPairing)
    notify(ui.stop)
    ui.task === nothing || wait(ui.task)
    nothing
end

refreshpair!(::Nothing, session) = nothing
function refreshpair!(ui::TerminalPairing, session)
    ui.view = pairingview(ui.pair, session)
    connected = count(device -> device.connected, ui.view.devices)
    ui.badges = iszero(connected) ? "◉" : "◉ " * repeat("●", connected)
    nothing
end

selectpair!(::Nothing, session) = nothing
function selectpair!(ui::TerminalPairing, session)
    viewpair!(ui.pair, session)
    refreshpair!(ui, session)
    ui.opened && Threads.@spawn invite!(ui.pair, session)
    nothing
end

collapsepair!(::Nothing) = nothing
collapsepair!(ui::TerminalPairing) = (ui.opened = false; nothing)

function openpair!(ui, session)
    ui.opened = true
    Threads.@spawn invite!(ui.pair, session)
    nothing
end

function paircommand!(model, text)
    words = split(text)
    first(words) == "/pair" || return false
    ui = model.pairing
    if ui === nothing
        attach!(model, "Pairing is disabled.")
    elseif length(words) == 1
        openpair!(ui, model.selected)
    elseif length(words) == 2 && words[2] == "certificate"
        sharecertificate!(model, ui.certificate)
    elseif length(words) == 3 && words[2] in ("allow", "watch", "revoke")
        id = tryparse(Int, words[3])
        id !== nothing && permit!(ui.pair, model.selected, id, words[2]) || attach!(model, "No such paired device.")
    else
        attach!(model, "Usage: /pair [certificate | allow|watch|revoke ID]")
    end
    true
end

function pairline!(buffer, area, y, text, style)
    line = Tachikoma.truncate_to_width(text, area.width)
    rect = Tachikoma.center(Tachikoma.Rect(area.x, y, area.width, 1), textwidth(line), 1)
    Tachikoma.set_string!(buffer, rect.x, rect.y, line, style, rect)
    rect
end

resetpair!(::Nothing) = nothing
resetpair!(ui::TerminalPairing) = (empty!(ui.buttons); nothing)

function pairbutton!(ui, buffer, area, y, label, style, action)
    rect = pairline!(buffer, area, y, label, style)
    push!(ui.buttons, PairButton(rect, action))
    nothing
end

pairavatar!(::Nothing, frame, area, accent) = area
function pairavatar!(ui::TerminalPairing, frame, area, accent)
    width = min(area.width, textwidth(ui.badges) + 2)
    avatar = Tachikoma.anchor(area, width, 1; h=:right)
    pairbutton!(ui, frame.buffer, avatar, avatar.y, ui.badges, accent, Val(:avatar))
    Tachikoma.Rect(area.x, area.y, area.width - width, 1)
end

function pairrow!(ui, buffer, area, y, device, accent, muted)
    label = "$(device.connected ? "●" : "○") $(device.device) $(device.id)"
    action = device.control ? "Make view-only" : "Allow control"
    width = textwidth(label) + 2
    total = width + textwidth(action)
    if device.connected && total <= area.width
        row = Tachikoma.center(Tachikoma.Rect(area.x, y, area.width, 1), total, 1)
        Tachikoma.set_string!(buffer, row.x, y, label, muted, row)
        button = Tachikoma.Rect(row.x + width, y, total - width, 1)
        pairbutton!(ui, buffer, button, y, action, restyle(accent; underline=true), PairControl(device.id, !device.control))
    else
        pairline!(buffer, area, y, label, muted)
    end
    nothing
end

drawpair!(::Nothing, frame, area, accent, muted) = false
function drawpair!(ui::TerminalPairing, frame, area, accent, muted)
    ui.opened && area.height >= 4 && area.width >= 18 || return false
    (; browser, phone, status, devices) = ui.view
    certificate = ui.certificate !== nothing
    browser === nothing && phone === nothing && isempty(status) && isempty(devices) && !certificate && return false
    qr = phone === nothing ? () : phone.qr
    showlink = browser !== nothing || isempty(status)
    links = Int(showlink) + Int(certificate)
    showscan = !isempty(qr) && length(first(qr)) <= area.width && length(qr) + 1 + links <= area.height
    notice = phone === nothing ? status : "Resize to show the QR code"
    body = showscan ? length(qr) : Int(!isempty(notice))
    gap = Int(body > 0 && links > 0)
    height = body + gap + links
    rows = min(length(devices), max(0, area.height - height - 1))
    y = area.y + (area.height - height - rows - Int(rows > 0)) ÷ 2
    if showscan
        ink = Tachikoma.Style(; fg=Tachikoma.ColorRGB(0, 0, 0), bg=Tachikoma.ColorRGB(255, 255, 255))
        for line in qr
            pairline!(frame.buffer, area, y, line, ink)
            y += 1
        end
    elseif body > 0
        pairline!(frame.buffer, area, y, notice, muted)
        y += 1
    end
    y += gap
    if browser !== nothing
        pairbutton!(ui, frame.buffer, area, y, "Open in browser ↗", restyle(accent; underline=true, hyperlink=browser.url), browser.url)
    elseif showlink
        pairline!(frame.buffer, area, y, "/pair for a fresh link", muted)
    end
    if certificate
        pairbutton!(ui, frame.buffer, area, y + Int(showlink), "Share phone certificate ↗", restyle(accent; underline=true), Val(:certificate))
    end
    for (i, device) in enumerate(@view devices[1:rows])
        pairrow!(ui, frame.buffer, area, y + links + i, device, accent, muted)
    end
    true
end

sharecertificate!(model, ::Nothing) = attach!(model, "Set trust_certificate in [pairing] to the public CA certificate.")
function sharecertificate!(model, path::String)
    opener = Sys.which(Sys.isapple() ? "open" : "xdg-open")
    if opener === nothing
        attach!(model, "Share this public certificate with your phone: $path")
    else
        command = Sys.isapple() ? `$opener -R $path` : `$opener $(dirname(path))`
        run(pipeline(ignorestatus(command); stdin=devnull, stdout=devnull, stderr=devnull); wait=false)
    end
    nothing
end

choosepair!(model, ui, ::Val{:avatar}) = ui.opened ? collapsepair!(ui) : openpair!(ui, model.selected)
choosepair!(model, ui, ::Val{:certificate}) = sharecertificate!(model, ui.certificate)
choosepair!(model, ui, url::String) = activate!(model, url)
choosepair!(model, ui, action::PairControl) = permit!(ui.pair, model.selected, action.id, action.control ? "allow" : "watch")

pairmouse!(model, ::Nothing, event) = false
function pairmouse!(model, ui::TerminalPairing, event)
    event.button === Tachikoma.mouse_left && !(event.shift || event.alt || event.ctrl) || return false
    index = findfirst(button -> contains(button.rect, event.x, event.y), ui.buttons)
    target = index === nothing ? nothing : (point(event), ui.buttons[index])
    if event.action === Tachikoma.mouse_press
        ui.pressed = target
        target !== nothing
    elseif event.action === Tachikoma.mouse_release && ui.pressed !== nothing
        pressed, ui.pressed = ui.pressed, nothing
        pressed === target && choosepair!(model, ui, last(pressed).action)
        true
    else
        ui.pressed !== nothing
    end
end
