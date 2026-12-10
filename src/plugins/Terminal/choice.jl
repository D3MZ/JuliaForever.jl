mutable struct ChoicePicker{K}
    kind::K
    input::TextInput
    list::SelectableList
    source::Vector{String}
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
commandpicker(draft) = ChoicePicker(Val(:commands), sort!(collect(keys(SLASHCOMMANDS))), draft)

caption(::Val{:commands}) = "Commands"
initialchoice(kind) = nothing

function choices(::Val{:commands}, source, query)
    needle = lowercase(lstrip(query, '/'))
    [ListItem(name, RESET) for name in source if occursin(needle, name)]
end

selected(picker::ChoicePicker) = selected(picker.list)
selected(list::SelectableList) = isempty(list.items) ? nothing : list.items[value(list)].content

function filterchoices!(picker; selected=nothing, offset=0)
    picker.list.items = choices(picker.kind, picker.source, strip(text(picker.input)))
    picker.pressed = nothing
    picker.list.offset = offset
    picker.list.last_area = Rect()
    set_value!(picker.list, something(findfirst(item -> item.content == selected, picker.list.items), 1))
    picker
end

preview(picker::ChoicePicker, theme) = theme

function choose!(model, ::Val{:commands}, choice)
    argument = SLASHCOMMANDS[choice] in COMMANDS_WITH_ARGUMENTS
    set_text!(model.input, argument ? choice * " " : choice)
    picker!(model, nothing)
end

choose!(model, picker::ChoicePicker, ::Nothing) = model
choose!(model, picker::ChoicePicker, choice) = choose!(model, picker.kind, choice)
choose!(model, picker::ChoicePicker) = choose!(model, picker, selected(picker))

function dispatchkey!(model, picker::ChoicePicker, event)
    picker.pressed = nothing
    if event.key in (:escape, :ctrl_c)
        picker!(model, nothing)
    elseif event.key in (:enter, :kp_enter, :tab)
        event.action !== key_repeat && choose!(model, picker)
    else
        edit!(picker, event)
    end
    model
end

function edit!(picker::ChoicePicker, event)
    picker.pressed = nothing
    !handle_key!(picker.list, event) && edit!(picker.input, event) && filterchoices!(picker)
end

function pasteinto!(model, picker::ChoicePicker, draft)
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

dispatchmouse!(model, picker::ChoicePicker, event) = !(event.shift || event.alt || event.ctrl) && (handle_mouse!(picker.input, event) || (clickselect!(picker, picker.list, event) && choose!(model, picker)))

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
