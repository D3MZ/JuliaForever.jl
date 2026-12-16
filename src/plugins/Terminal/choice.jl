mutable struct ChoicePicker{K,T}
    kind::K
    input::TextInput
    list::SelectableList
    source::Vector{T}
    width::Int
    message::String
    pressed::Union{Nothing,CellPoint}
end

function ChoicePicker(kind, source, query=""; message="")
    picker = ChoicePicker(kind, TextInput(; text=String(query), label="Filter  "), SelectableList(ListItem[]; focused=true), source, choicewidth(source), message, nothing)
    filterchoices!(picker; selected=initialchoice(kind))
    picker
end

choicewidth(source) = maximum(textwidth, source; init=0) + 5
commandpicker(draft) = ChoicePicker(Val(:commands), commandcompletions("/"), draft)

caption(::Val{:commands}) = "Commands"
initialchoice(kind) = nothing

function choices(::Val{:commands}, source, query)
    needle = lowercase(lstrip(query, '/'))
    [ListItem(name, RESET) for name in source if occursin(needle, name)]
end

selected(picker::ChoicePicker) = selected(picker.list)
selected(list::SelectableList) = isempty(list.items) ? nothing : list.items[value(list)].content

function filterchoices!(picker; selected=nothing, index=1, offset=0)
    picker.list.items = choices(picker.kind, picker.source, strip(text(picker.input)))
    picker.pressed = nothing
    picker.list.offset = offset
    picker.list.last_area = Rect()
    set_value!(picker.list, selected === nothing ? index : something(findfirst(item -> item.content == selected, picker.list.items), 1))
    picker
end

preview(picker::ChoicePicker, theme) = theme

function choose!(model, ::Val{:commands}, choice)
    set_text!(model.input, commanddraft(SLASHCOMMANDS[choice]))
    picker!(model, nothing)
end

choose!(model, picker::ChoicePicker, ::Nothing) = model
choose!(model, picker::ChoicePicker, choice) = choose!(model, picker.kind, choice)
choose!(model, picker::ChoicePicker) = choose!(model, picker, selected(picker))

function edit!(picker::ChoicePicker, event)
    if handle_key!(picker.list, event)
        navigated!(picker)
    elseif edit!(picker.input, event)
        navigated!(picker)
        filterchoices!(picker)
    end
end

navigated!(picker) = nothing
function insertdraft!(picker::ChoicePicker, draft)
    insertdraft!(picker.input, draft)
    filterchoices!(picker)
end

function selectmouse!(list, event)
    used = handle_mouse!(list, event)
    if used && event.button in (Tachikoma.mouse_scroll_up, Tachikoma.mouse_scroll_down)
        set_value!(list, clamp(value(list), list.offset + 1, list.offset + list.last_area.height))
    end
    used
end

function clickselect!(picker, list, event)
    if event.button === mouse_left && event.action === mouse_press
        picker.pressed = handle_mouse!(list, event) ? point(event) : nothing
        false
    elseif event.button === mouse_left && event.action === mouse_release
        pressed, picker.pressed = picker.pressed, nothing
        pressed === point(event) && handle_mouse!(list, press(event))
    else
        picker.pressed = nothing
        selectmouse!(list, event)
        false
    end
end

function drawchoice!(picker, area, buffer; title=caption(picker.kind), hint="↑↓ Move   Enter Select   Esc Close", apply=nothing)
    buttonwidth = apply === nothing ? 0 : intrinsic_size(apply)[1] + 2
    width = max(picker.width, textwidth(title), textwidth(picker.message), textwidth(hint) + buttonwidth)
    status = Int(!isempty(picker.message))
    inner = preferencepanel(buffer, area, title, width, max(1, length(picker.source)) + 3 + status)
    info, footer = drawfiltered!(buffer, inner, picker.input, picker.list, emptychoices(picker.kind); details=status)
    preferenceline!(buffer, info, picker.message, tstyle(:text_dim))
    preferencefooter!(buffer, footer, hint, apply)
end

emptychoices(::Val{:commands}) = "No matching commands"
