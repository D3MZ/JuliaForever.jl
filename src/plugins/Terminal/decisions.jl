mutable struct Requests
    banner::Vector{String}
    screens::Vector{Decision}
    composer::Rect
    answer::String
end
Requests() = Requests(String[], Decision[], Rect(), "")

function refreshrequests!(model, host::Host)
    requests = model.requests
    empty!(requests.banner)
    empty!(requests.screens)
    requests.answer = ""
    lock(host.state) do value
        desk = value[].desk
        append!(requests.screens, (item for item in desk.pending if item.client == "terminal"))
        items = questions(desk)
        if !isempty(items)
            item = first(items)
            title = item.kind == :approval ? "Approval" : "Question"
            push!(requests.banner, "$title · $(item.chat)   $(join(split(sanitize(item.prompt)), ' '))")
            choices = join(("$index $(sanitize(choice))" for (index, choice) in enumerate(item.choices)), "   ")
            requests.answer = "/answer $(shortid(item)) "
            push!(requests.banner, "Tab · Reply    /questions ($(length(items)))    $choices")
        end
    end
    model
end

receive!(model, notice, ::Val{:controls}) = refreshrequests!(model, model.submit.x)
function receive!(model, notice, ::Val{:navigate})
    if notice.value == "terminal"
        host = model.submit.x
        attach!(model, visible(hoststate(host).sessions[notice.session]))
        restoreturns!(model, host)
    end
    model
end

function capture!(requests, frame, composer)
    if !isempty(requests.screens)
        area = frame.area
        text = join((Tachikoma.buffer_to_text(frame.buffer, Rect(area.x, y, area.width, 1)) for y in area.y:bottom(area) if !(composer.y <= y <= bottom(composer))), '\n')
        foreach(item -> deliver!(item, text), requests.screens)
        empty!(requests.screens)
    end
end

function review!(model, command, draft)
    result = model.submit(draft)
    lines = String.(split(sanitize(string(result)), '\n'))
    title = titlecase(string(command)) * " · Esc close"
    hotkeys!(model, ScrollPane(lines; word_wrap=true, following=false, block=Block(; title)))
end
