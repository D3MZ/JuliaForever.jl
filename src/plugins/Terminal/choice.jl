mutable struct ChoicePicker{K}
    kind::K
    input::Tachikoma.TextInput
    list::Tachikoma.SelectableList
    source::Vector{String}
    width::Int
    message::String
    pressed::Union{Nothing,CellPoint}
end

function ChoicePicker(kind, source, query=""; message="")
    picker = ChoicePicker(kind, Tachikoma.TextInput(; text=String(query), label="Filter  "), Tachikoma.SelectableList(Tachikoma.ListItem[]; focused=true), source, choicewidth(source), message, nothing)
    filterchoices!(picker; selected=initialchoice(kind))
    picker
end

choicewidth(source) = maximum(textwidth, source; init=0) + 5
commandpicker(draft) = ChoicePicker(Val(:commands), sort!(collect(keys(SLASHCOMMANDS))), draft)

caption(::Val{:commands}) = "Commands"
initialchoice(kind) = nothing

function choices(::Val{:commands}, source, query)
    needle = lowercase(lstrip(query, '/'))
    [Tachikoma.ListItem(name, Tachikoma.RESET) for name in source if occursin(needle, name)]
end

selectedchoice(picker::ChoicePicker) = isempty(picker.list.items) ? nothing : picker.list.items[Tachikoma.value(picker.list)].content

function filterchoices!(picker; selected=nothing, offset=0)
    picker.list.items = choices(picker.kind, picker.source, strip(Tachikoma.text(picker.input)))
    picker.pressed = nothing
    picker.list.offset = offset
    picker.list.last_area = Tachikoma.Rect()
    Tachikoma.set_value!(picker.list, something(findfirst(item -> item.content == selected, picker.list.items), 1))
end

preview(picker::ChoicePicker, theme) = theme

function choose!(model, ::Val{:commands}, choice)
    argument = SLASHCOMMANDS[choice] in COMMANDS_WITH_ARGUMENTS
    Tachikoma.set_text!(model.input, argument ? choice * " " : choice)
    picker!(model, nothing)
end

choose!(model, picker::ChoicePicker, ::Nothing) = nothing
choose!(model, picker::ChoicePicker, choice) = choose!(model, picker.kind, choice)
choose!(model, picker::ChoicePicker) = choose!(model, picker, selectedchoice(picker))

function dispatchkey!(model, picker::ChoicePicker, event)
    picker.pressed = nothing
    if event.key in (:escape, :ctrl_c)
        picker!(model, nothing)
    elseif event.key in (:enter, :kp_enter, :tab)
        event.action !== Tachikoma.key_repeat && choose!(model, picker)
    else
        choicekey!(picker, event)
    end
    nothing
end

function choicekey!(picker, event)
    picker.pressed = nothing
    !Tachikoma.handle_key!(picker.list, event) && editinput!(picker.input, event) && filterchoices!(picker)
end

function pasteinto!(model, picker::ChoicePicker, draft)
    insertdraft!(picker.input, draft)
    filterchoices!(picker)
end

function selectmouse!(list, event)
    used = Tachikoma.handle_mouse!(list, event)
    if used && event.button in (Tachikoma.mouse_scroll_up, Tachikoma.mouse_scroll_down)
        Tachikoma.set_value!(list, clamp(Tachikoma.value(list), list.offset + 1, list.offset + list.last_area.height))
    end
    used
end

function clickselect!(picker, list, event)
    if event.button === Tachikoma.mouse_left && event.action === Tachikoma.mouse_press
        picker.pressed = Tachikoma.handle_mouse!(list, event) ? point(event) : nothing
    elseif event.button === Tachikoma.mouse_left && event.action === Tachikoma.mouse_release
        pressed, picker.pressed = picker.pressed, nothing
        return pressed === point(event) && Tachikoma.handle_mouse!(list, press(event))
    else
        picker.pressed = nothing
        selectmouse!(list, event)
    end
    false
end

function dispatchmouse!(model, picker::ChoicePicker, event)
    !(event.shift || event.alt || event.ctrl) && (Tachikoma.handle_mouse!(picker.input, event) || (clickselect!(picker, picker.list, event) && choose!(model, picker)))
end

function drawchoice!(picker, area, buffer; title=caption(picker.kind), hint="↑↓ Move   Enter Select   Esc Close", apply=nothing)
    buttonwidth = apply === nothing ? 0 : Tachikoma.intrinsic_size(apply)[1] + 2
    width = max(picker.width, textwidth(title), textwidth(picker.message), textwidth(hint) + buttonwidth)
    status = Int(!isempty(picker.message))
    inner = preferencepanel(buffer, area, title, width, max(1, length(picker.source)) + 3 + status)
    input = Tachikoma.anchor(inner, inner.width, min(inner.height, 1); v=:top)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height >= 3); v=:bottom)
    status = min(status, max(0, inner.height - 3))
    info = Tachikoma.Rect(inner.x, footer.y - status, inner.width, status)
    rows = Tachikoma.margin(inner; top=input.height, bottom=footer.height + info.height)
    drawpreferenceinput!(picker.input, input, buffer)
    drawpreferencelist!(picker.list, rows, buffer)
    muted = Tachikoma.tstyle(:text_dim)
    isempty(picker.list.items) && preferenceline!(buffer, rows, emptychoices(picker.kind), muted)
    preferenceline!(buffer, info, picker.message, muted)
    preferencefooter!(buffer, footer, hint, apply)
end

emptychoices(::Val{:commands}) = "No matching commands"
