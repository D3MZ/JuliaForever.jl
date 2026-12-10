mutable struct ChoicePicker{K}
    kind::K
    input::Tachikoma.TextInput
    list::Tachikoma.SelectableList
    source::Vector{String}
    pressed::Union{Nothing,CellPoint}
end

function ChoicePicker(kind::Val, source, query="")
    picker = ChoicePicker(kind, Tachikoma.TextInput(; text=String(query), label="Filter  "), Tachikoma.SelectableList(Tachikoma.ListItem[]; focused=true), source, nothing)
    filterchoices!(picker)
    picker
end

modelids(::Nothing) = String[]
modelids(settings) = unique!(filter(!isempty, [settings.model.model, fastsettings(settings).model]))
modelpicker(model) = ChoicePicker(Val(:model), modelids(terminalsettings(model.submit)))
commandpicker(draft) = ChoicePicker(Val(:commands), sort!(collect(keys(SLASHCOMMANDS))), draft)

caption(::Val{:commands}) = "Commands"
caption(::Val{:model}) = "Model"

function choices(::Val{:commands}, source, query)
    needle = lowercase(lstrip(query, '/'))
    [Tachikoma.ListItem(name, Tachikoma.RESET) for name in source if occursin(needle, name)]
end

function choices(::Val{:model}, source, query)
    needle = lowercase(query)
    items = [Tachikoma.ListItem(name, Tachikoma.RESET) for name in source if occursin(needle, lowercase(name))]
    if !isempty(query) && !any(isspace, query) && query ∉ source
        pushfirst!(items, Tachikoma.ListItem(query, Tachikoma.RESET; prefix="Use "))
    end
    items
end

function filterchoices!(picker)
    picker.list.items = choices(picker.kind, picker.source, strip(Tachikoma.text(picker.input)))
    picker.pressed = nothing
    picker.list.offset = 0
    picker.list.last_area = Tachikoma.Rect()
    Tachikoma.set_value!(picker.list, 1)
end

preview(picker::ChoicePicker, theme) = theme

function choose!(model, ::Val{:commands}, choice)
    argument = SLASHCOMMANDS[choice] in COMMANDS_WITH_ARGUMENTS
    Tachikoma.set_text!(model.input, argument ? choice * " " : choice)
    picker!(model, nothing)
end

function choose!(model, action::Val{:model}, choice)
    picker!(model, nothing)
    attach!(model, terminalsubmit(model.submit, model, action, choice, "/model $choice"))
end

function choose!(model, picker::ChoicePicker)
    list = picker.list
    isempty(list.items) || choose!(model, picker.kind, list.items[Tachikoma.value(list)].content)
end

function dispatchkey!(model, picker::ChoicePicker, event)
    picker.pressed = nothing
    if event.key in (:escape, :ctrl_c)
        picker!(model, nothing)
    elseif event.key in (:enter, :kp_enter, :tab)
        event.action !== Tachikoma.key_repeat && choose!(model, picker)
    elseif !Tachikoma.handle_key!(picker.list, event) && editinput!(picker.input, event)
        filterchoices!(picker)
    end
    nothing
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

function drawchoice!(picker, area, buffer)
    hint = "↑↓ Move   Enter Select   Esc Close"
    width = maximum(item -> textwidth(item.content) + textwidth(item.prefix) + 3, picker.list.items; init=textwidth(hint))
    inner = preferencepanel(buffer, area, caption(picker.kind), width, max(1, length(picker.list.items)) + 2)
    input = Tachikoma.anchor(inner, inner.width, min(inner.height, 1); v=:top)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height >= 3); v=:bottom)
    rows = Tachikoma.margin(inner; top=input.height, bottom=footer.height)
    drawpreferenceinput!(picker.input, input, buffer)
    drawpreferencelist!(picker.list, rows, buffer)
    muted = Tachikoma.tstyle(:text_dim)
    isempty(picker.list.items) && preferenceline!(buffer, rows, emptychoices(picker.kind), muted)
    preferenceline!(buffer, footer, hint, muted)
end

emptychoices(::Val{:commands}) = "No matching commands"
emptychoices(::Val{:model}) = "Enter a model ID without spaces"
