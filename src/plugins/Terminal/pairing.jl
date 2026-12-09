mutable struct TerminalPairing{H,P}
    host::H
    pair::P
    stop::Base.Event
    task::Union{Nothing,Task}
    view::PairView
    opened::Bool
    avatar::Tachikoma.Rect
    browser::Tachikoma.Rect
    pressed::Union{Nothing,Tuple{Int,Int}}
    badges::String
end

function TerminalPairing(host, settings)
    changed = session -> publishhost(host, Notice(session, :pairing, :presence, nothing))
    TerminalPairing(host, Pairing(settings, changed), Base.Event(), nothing, PairView(), true, Tachikoma.Rect(), Tachikoma.Rect(), nothing, "◉")
end

function servepairing(ui, session)
    pair = ui.pair
    settings = pair.settings
    server = serveweb(ui.host; host="127.0.0.1", port=0, pairing=pair, read_header_timeout=settings.connect_seconds, read_timeout=settings.presence_seconds)
    gateway = nothing
    try
        port = HTTP.port(server)
        pairendpoint!(pair, PairBrowser, "127.0.0.1:$port")
        gateway = pairgateway(pair, session, port)
        watchgateway(pair, session, gateway)
        invite!(pair, lock(state -> something(state.terminal, session), pair.state))
        wait(ui.stop)
    finally
        gateway === nothing || close(gateway)
        HTTP.forceclose(server)
        lock(pair.state) do state
            state.expiry === nothing || close(state.expiry)
        end
    end
    nothing
end

watchgateway(pair, session, ::Nothing) = nothing
function watchgateway(pair, session, gateway::PairGateway)
    Threads.@spawn begin
        wait(gateway.process)
        phoneerror!(pair, session, "Phone: hybrid TLS gateway stopped.")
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
    elseif length(words) == 3 && words[2] in ("allow", "watch", "revoke")
        id = tryparse(Int, words[3])
        id !== nothing && permit!(ui.pair, model.selected, id, words[2]) || attach!(model, "No such paired device.")
    else
        attach!(model, "Usage: /pair [allow|watch|revoke ID]")
    end
    true
end

function pairline!(buffer, area, y, text, style)
    line = Tachikoma.truncate_to_width(text, area.width)
    rect = Tachikoma.center(Tachikoma.Rect(area.x, y, area.width, 1), textwidth(line), 1)
    Tachikoma.set_string!(buffer, rect.x, rect.y, line, style, rect)
    rect
end

pairavatar!(::Nothing, frame, area, accent) = area
function pairavatar!(ui::TerminalPairing, frame, area, accent)
    width = min(area.width, textwidth(ui.badges) + 2)
    ui.avatar = Tachikoma.anchor(area, width, 1; h=:right)
    pairline!(frame.buffer, ui.avatar, ui.avatar.y, ui.badges, accent)
    Tachikoma.Rect(area.x, area.y, area.width - width, 1)
end

function drawpair!(::Nothing, frame, area, accent, muted)
    false
end
function drawpair!(ui::TerminalPairing, frame, area, accent, muted)
    ui.browser = Tachikoma.Rect()
    ui.opened && area.height >= 4 && area.width >= 18 || return false
    (; browser, phone, status, devices) = ui.view
    browser === nothing && phone === nothing && isempty(status) && isempty(devices) && return false
    qr = phone === nothing ? () : phone.qr
    showscan = !isempty(qr) && length(first(qr)) <= area.width && length(qr) + 4 <= area.height
    height = 4 + (showscan ? length(qr) : 0)
    rows = min(length(devices), max(0, area.height - height - 2))
    y = area.y + (area.height - height - (rows > 0 ? rows + 1 : 0)) ÷ 2
    pairline!(frame.buffer, area, y, showscan ? "Scan to watch" : "Pair devices", accent)
    if showscan
        ink = Tachikoma.Style(; fg=Tachikoma.ColorRGB(0, 0, 0), bg=Tachikoma.ColorRGB(255, 255, 255))
        for line in qr
            y += 1
            pairline!(frame.buffer, area, y, line, ink)
        end
    elseif phone !== nothing
        y += 1
        pairline!(frame.buffer, area, y, "Resize to show the QR code", muted)
    elseif !isempty(status)
        y += 1
        pairline!(frame.buffer, area, y, status, muted)
    elseif isempty(devices)
        y += 1
        pairline!(frame.buffer, area, y, "Phone QR · configure HTTPS in [pairing]", muted)
    end
    if browser !== nothing
        ui.browser = pairline!(frame.buffer, area, y + 2, "Open in browser ↗", restyle(accent; underline=true, hyperlink=browser.url))
    else
        pairline!(frame.buffer, area, y + 2, "/pair for a fresh link", muted)
    end
    if rows > 0
        for (i, device) in enumerate(@view devices[1:rows])
            label = "$(device.connected ? "●" : "○") $(device.device) $(device.id)  ·  $(device.control ? "Control" : "Watch")"
            pairline!(frame.buffer, area, y + 3 + i, label, muted)
        end
        y + 4 + rows <= Tachikoma.bottom(area) && pairline!(frame.buffer, area, y + 4 + rows, "/pair allow|watch|revoke ID", muted)
    end
    true
end

pairmouse!(model, ::Nothing, event) = false
function pairmouse!(model, ui::TerminalPairing, event)
    event.button === Tachikoma.mouse_left && !(event.shift || event.alt || event.ctrl) || return false
    avatar = contains(ui.avatar, event.x, event.y)
    browser = contains(ui.browser, event.x, event.y)
    if event.action === Tachikoma.mouse_press
        ui.pressed = avatar || browser ? point(event) : nothing
        ui.pressed !== nothing
    elseif event.action === Tachikoma.mouse_release && ui.pressed !== nothing
        pressed, ui.pressed = ui.pressed, nothing
        if pressed == point(event)
            avatar && (ui.opened ? collapsepair!(ui) : openpair!(ui, model.selected))
            browser && ui.view.browser !== nothing && activate!(model, ui.view.browser.url)
        end
        true
    else
        ui.pressed !== nothing
    end
end
