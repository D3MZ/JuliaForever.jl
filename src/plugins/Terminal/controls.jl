function refreshscreens!(model, host::Host)
    empty!(model.screens)
    lock(host.state) do value
        append!(model.screens, (item for (_, item) in screens(value[], "terminal")))
    end
    model
end

receive!(model, notice, ::Val{:controls}) = refreshscreens!(model, model.submit.x)
function receive!(model, notice, ::Val{:navigate})
    if notice.value == "terminal"
        host = model.submit.x
        attach!(model, visible(hoststate(host).sessions[notice.session]))
        restoreturns!(model, host)
    end
    model
end

function capture!(model, frame)
    area, composer = frame.area, model.composer
    text = join((Tachikoma.buffer_to_text(frame.buffer, Rect(area.x, y, area.width, 1)) for y in area.y:bottom(area) if !(composer.y <= y <= bottom(composer))), '\n')
    foreach(item -> put!(item, text), model.screens)
    empty!(model.screens)
end

function review!(model, command, draft)
    result = model.submit(draft)
    lines = String.(split(sanitize(string(result)), '\n'))
    title = titlecase(string(command)) * " · Esc close"
    hotkeys!(model, ScrollPane(lines; word_wrap=true, following=false, block=Block(; title)))
end
