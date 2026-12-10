struct Preference
    section::Symbol
    key::Symbol
    label::String
    detail::String
    value::Union{String,Bool,Int,Nothing,Tachikoma.Theme}
end

preferences(section, ::Nothing, fields) = ()
preferences(section, values, fields) = (Preference(section, key, label, detail, getproperty(values, key)) for (key, label, detail) in fields)

function preferences(settings)
    model, fast = settings.model, fastsettings(settings)
    rows = Preference[
        Preference(:model, :model, "Model", "Regular model ID for $(model.protocol).", model.model),
        Preference(:fast, :model, "Fast model", "Model for summaries and tool labels. Leave empty to disable.", fast.model),
        Preference(:appearance, :theme, "Theme", "Preview a palette before applying it.", palette(settings)),
        Preference(:skills, :selected, "Skills", "Space-separated skill names from your configured roots.", join(settings.skills.selected, ' ')),
        Preference(:tool_results, :inline_bytes, "Inline tool result bytes", "Larger Julia tool results are passed by reference.", resultbudget(settings)),
        Preference(:codex, :enabled, "Codex media", "Load Codex media tools. Restart to apply.", codexenabled(settings)),
    ]
    if supportsreasoning(model)
        insert!(rows, 2, Preference(:model, :thinking, "Thinking", "Reasoning effort for the regular model.", model.thinking))
        insert!(rows, 4, Preference(:fast, :thinking, "Fast thinking", "Reasoning effort for the fast model.", fast.thinking))
    end
    Val(model.protocol) isa ChatGPT && push!(rows, Preference(:model, :cache_affinity, "Prompt cache affinity", "Keep ChatGPT requests on a stable prompt cache route.", model.cache_affinity))
    append!(rows, preferences(:read, get(settings, :read, nothing), (
        (:max_lines, "Read max lines", "Maximum text lines returned per read."),
        (:max_bytes, "Read max bytes", "Maximum text bytes returned per read."),
        (:image_width, "Read image width", "Maximum image width in pixels."),
        (:image_height, "Read image height", "Maximum image height in pixels."),
        (:image_base64_bytes, "Read image bytes", "Maximum base64 image bytes returned per read."),
    )))
    append!(rows, preferences(:pairing, get(settings, :pairing, nothing), (
        (:enabled, "Device pairing", "Allow pairing a browser or phone. Restart to apply."),
        (:invite_seconds, "Pair invite timeout", "Seconds before an invite expires. Restart to apply."),
        (:presence_seconds, "Pair presence timeout", "Seconds before an idle device disconnects. Restart to apply."),
        (:connect_seconds, "Pair connect timeout", "Seconds allowed to connect. Restart to apply."),
        (:bind, "Pair bind address", "Private bind address for the pairing gateway. Restart to apply."),
        (:host, "Pair hostname", "Hostname sent in pairing invites. Restart to apply."),
        (:port, "Pair port", "TLS port for the pairing gateway. Restart to apply."),
        (:certificate, "Pair TLS certificate", "Path to the gateway's TLS certificate. Restart to apply."),
        (:trust_certificate, "Pair trust certificate", "Path to the public CA shared with phones. Restart to apply."),
        (:haproxy, "Pair HAProxy command", "HAProxy executable for the gateway. Restart to apply."),
        (:qrencode, "Pair QR command", "qrencode executable for phone invites. Restart to apply."),
    )))
    rows
end

preferencecaption(value) = string(value)
preferencecaption(value::Bool) = value ? "On" : "Off"
preferencecaption(value::String) = isempty(value) ? "—" : filter(isprint, value)
preferencecaption(::Nothing) = "Unlimited"
preferencecaption(theme::Tachikoma.Theme) = themelabel(theme)
preferencecaption(row::Preference) = row.section === :fast && row.key === :model && isempty(row.value) ? "Off" : preferencecaption(row.value)

mutable struct SettingsPicker
    rows::Vector{Preference}
    visible::Vector{Int}
    list::Tachikoma.SelectableList
    search::Tachikoma.TextInput
    editor::Union{Nothing,Tachikoma.TextInput,Tachikoma.SelectableList,ThemePicker}
    pressed::Union{Nothing,Tuple{Int,Int}}
    message::String
end

function SettingsPicker(settings, query="")
    menu = SettingsPicker(preferences(settings), Int[], Tachikoma.SelectableList(Tachikoma.ListItem[]; focused=true), Tachikoma.TextInput(; text=String(query), label="Filter  "), nothing, nothing, "")
    filtersettings!(menu)
    menu
end

preview(menu::SettingsPicker, theme) = preview(menu.editor, theme)
preview(::Union{Tachikoma.TextInput,Tachikoma.SelectableList}, theme) = theme

function matches(row::Preference, words)
    key = replace("$(row.section) $(row.key)", '_' => ' ')
    label = lowercase(row.label * " " * key)
    all(word -> occursin(word, label), words)
end

function filtersettings!(menu; selected=1, offset=0)
    words = split(replace(lowercase(Tachikoma.text(menu.search)), r"[._-]" => " "))
    menu.visible = findall(row -> matches(row, words), menu.rows)
    width = maximum(row -> textwidth(row.label), menu.rows)
    menu.list.items = [Tachikoma.ListItem(rpad(row.label, width) * "  " * preferencecaption(row), Tachikoma.RESET) for row in @view menu.rows[menu.visible]]
    menu.list.offset = offset
    menu.list.last_area = Tachikoma.Rect()
    Tachikoma.set_value!(menu.list, selected)
end

currentpreference(menu) = menu.rows[menu.visible[Tachikoma.value(menu.list)]]

function refreshsettings!(model, menu, message)
    menu.rows = preferences(terminalsettings(model.submit))
    filtersettings!(menu; selected=Tachikoma.value(menu.list), offset=menu.list.offset)
    menu.editor = nothing
    menu.message = strip(message)
end

savepreference(callback::Base.Fix1{typeof(submit),H}, row, value) where {H<:Host} = setpreferences!(callback.x, (; row.section => (; row.key => value)), "")

function applypreference!(model, menu, result::InvalidCommand)
    menu.editor.error_msg = result.message
end

function applypreference!(model, menu, value)
    row = currentpreference(menu)
    message = isequal(value, row.value) ? "" : savepreference(model.submit, row, value)
    refreshsettings!(model, menu, message)
end

function editpreference!(model, menu, row, ::Val, value::Bool)
    applypreference!(model, menu, !value)
end

editpreference!(model, menu, row, ::Val, theme::Tachikoma.Theme) = menu.editor = ThemePicker(theme)
function editpreference!(model, menu, row, ::Val{:thinking}, level::String)
    selected = something(findfirst(==(level), THINKING_LEVELS), firstindex(THINKING_LEVELS))
    menu.editor = Tachikoma.SelectableList([Tachikoma.ListItem(choice, Tachikoma.RESET) for choice in THINKING_LEVELS]; selected, focused=true)
end
editpreference!(model, menu, row, ::Val, value) = menu.editor = Tachikoma.TextInput(; text=value === nothing ? "" : filter(isprint, string(value)))

function choose!(model, menu::SettingsPicker, ::Nothing)
    if !isempty(menu.visible)
        row = currentpreference(menu)
        menu.message = ""
        editpreference!(model, menu, row, Val(row.key), row.value)
    end
end

choose!(model, menu::SettingsPicker, input::Tachikoma.TextInput) = applypreference!(model, menu, parsepreference(currentpreference(menu), strip(Tachikoma.text(input))))
choose!(model, menu::SettingsPicker, list::Tachikoma.SelectableList) = applypreference!(model, menu, THINKING_LEVELS[Tachikoma.value(list)])
function choose!(model, menu::SettingsPicker, picker::ThemePicker)
    theme = preview(picker)
    selecttheme!(model, theme)
    status = savetheme(model.submit, theme)
    refreshsettings!(model, menu, status == themestatus(theme) ? "" : status)
end

parsepreference(row, text) = parsepreference(row, Val(row.key), row.value, text)
parsepreference(row, ::Val, value, text) = String(text)
parsepreference(row, ::Val{:selected}, ::String, text) = Tuple(String.(split(text)))
function parsepreference(row, ::Val{:model}, ::String, text)
    if row.section === :fast && text == "off"
        ""
    elseif any(isspace, text) || (isempty(text) && row.section === :model)
        InvalidCommand("Enter a model ID without spaces.")
    else
        String(text)
    end
end

preferencebounds(::Val) = 1:typemax(Int)
preferencebounds(::Val{:presence_seconds}) = 2:typemax(Int)
preferencebounds(::Val{:port}) = 1:65535
preferencebounds(::Val{:max_bytes}) = 1:(typemax(Int) - 1)
preferencebounds(::Val{:inline_bytes}) = 0:typemax(Int)
function parsepreference(row, key::Val, current::Union{Int,Nothing}, text)
    value, bounds = tryparse(Int, text), preferencebounds(key)
    requirement = last(bounds) == typemax(Int) ? "at least $(first(bounds))" : "between $(first(bounds)) and $(last(bounds))"
    value !== nothing && value in bounds ? value : InvalidCommand("Enter an integer $requirement.")
end

back!(model, menu::SettingsPicker, ::Nothing) = picker!(model, nothing)
back!(model, menu::SettingsPicker, editor) = menu.editor = nothing

function dispatchkey!(model, menu::SettingsPicker, event)
    menu.pressed = nothing
    settingskey!(model, menu, event, Val(event.key))
end
settingskey!(model, menu, event, ::Val) = settingsedit!(menu, menu.editor, event)
settingskey!(model, menu, event, ::Union{Val{:escape},Val{:ctrl_c}}) = event.action !== Tachikoma.key_repeat && back!(model, menu, menu.editor)
settingskey!(model, menu, event, ::Union{Val{:enter},Val{:kp_enter}}) = event.action !== Tachikoma.key_repeat && choose!(model, menu, menu.editor)
function settingskey!(model, menu, event, ::Val{:char})
    if event.char == ' ' && menu.editor === nothing && isempty(menu.search.buffer)
        event.action !== Tachikoma.key_repeat && choose!(model, menu, nothing)
    else
        settingsedit!(menu, menu.editor, event)
    end
end

function settingsedit!(menu, ::Nothing, event)
    if !Tachikoma.handle_key!(menu.list, event) && editinput!(menu.search, event)
        filtersettings!(menu)
    end
end
settingsedit!(menu, input::Tachikoma.TextInput, event) = editinput!(input, event)
settingsedit!(menu, list::Tachikoma.SelectableList, event) = Tachikoma.handle_key!(list, event)
function settingsedit!(menu, picker::ThemePicker, event)
    event.key in (:tab, :backtab) ? (event.action !== Tachikoma.key_repeat && (menu.editor = pick(picker, Val(event.key)))) : Tachikoma.handle_key!(picker.list, event)
end

function editinput!(input, event)
    if event.key === :ctrl && event.char == 'u'
        changed = !isempty(input.buffer)
        Tachikoma.clear!(input)
        input.error_msg = ""
        changed
    elseif Tachikoma.handle_key!(input, event)
        input.error_msg = ""
        event.key in (:char, :backspace, :delete)
    else
        false
    end
end

pasteinto!(model, menu::SettingsPicker, text) = pastesetting!(menu, menu.editor, text)
function pastesetting!(menu, ::Nothing, text)
    pastesetting!(menu, menu.search, text)
    filtersettings!(menu)
end
function pastesetting!(menu, input::Tachikoma.TextInput, text)
    chars = collect(filter(isprint, replace(text, r"[\r\n\t]+" => " ")))
    splice!(input.buffer, (input.cursor + 1):input.cursor, chars)
    input.cursor += length(chars)
    input.error_msg = ""
end
pastesetting!(menu, editor, text) = nothing

dispatchmouse!(model, menu::SettingsPicker, event) = settingsmouse!(model, menu, menu.editor, event)
settingsmouse!(model, menu, ::Nothing, event) = Tachikoma.handle_mouse!(menu.search, event) || clicksetting!(model, menu, menu.list, event)
settingsmouse!(model, menu, input::Tachikoma.TextInput, event) = Tachikoma.handle_mouse!(input, event)
settingsmouse!(model, menu, list::Tachikoma.SelectableList, event) = clicksetting!(model, menu, list, event)
settingsmouse!(model, menu, picker::ThemePicker, event) = clicksetting!(model, menu, picker.list, event)

function clicksetting!(model, menu, list, event)
    if event.button === Tachikoma.mouse_left && event.action === Tachikoma.mouse_press
        menu.pressed = Tachikoma.handle_mouse!(list, event) ? point(event) : nothing
        menu.pressed !== nothing
    elseif event.button === Tachikoma.mouse_left && event.action === Tachikoma.mouse_release
        pressed, menu.pressed = menu.pressed, nothing
        pressed === point(event) && choose!(model, menu, menu.editor)
    elseif event.action === Tachikoma.mouse_press && contains(list.last_area, event.x, event.y) && event.button in (Tachikoma.mouse_scroll_up, Tachikoma.mouse_scroll_down)
        menu.pressed = nothing
        Tachikoma.set_value!(list, Tachikoma.value(list) + (event.button === Tachikoma.mouse_scroll_up ? -1 : 1))
        true
    else
        false
    end
end

function preferencepanel(buffer, area, title, width, height)
    box = Tachikoma.center(area, width + 4, min(height + 4, max(1, area.height - 2)))
    block = Tachikoma.Block(; title=Tachikoma.truncate_to_width(title, box.width - 6; ellipsis=""))
    Tachikoma.margin(Tachikoma.render(block, box, buffer); left=1, right=1, top=1, bottom=1)
end

function preferenceline!(buffer, area, text, style)
    area.height > 0 && Tachikoma.set_string!(buffer, area.x, area.y, text, style, area)
    nothing
end

function drawpreferenceinput!(input, area, buffer)
    input.style = Tachikoma.tstyle(:text)
    input.label_style = Tachikoma.tstyle(:text_dim)
    input.cursor_style = Tachikoma.Style(; fg=Tachikoma.theme().bg, bg=Tachikoma.tstyle(:primary).fg)
    input.error_style = Tachikoma.tstyle(:error)
    if area.width > textwidth(input.label) && area.height > 0
        Tachikoma.render(input, area, buffer)
    else
        input.last_area = Tachikoma.Rect()
    end
end

function drawpreferencelist!(list, area, buffer)
    list.highlight_style = Tachikoma.tstyle(:primary; bold=true)
    list.offset = min(list.offset, max(0, length(list.items) - area.height))
    list.last_area = Tachikoma.Rect()
    Tachikoma.render(list, area, buffer)
end

drawsettings!(menu, area, buffer) = drawsettings!(menu, area, buffer, menu.editor)
drawsettings!(menu, area, buffer, picker::ThemePicker) = drawthemes!(picker, area, buffer)
function drawsettings!(menu, area, buffer, ::Nothing)
    shortcuts = "↑↓ Move   PgUp/PgDn Jump   Enter/Space Edit   Esc Close"
    hint = isempty(menu.search.buffer) ? shortcuts : "↑↓ Move   PgUp/PgDn Jump   Enter Edit   Esc Close"
    inner = preferencepanel(buffer, area, "Settings", textwidth(shortcuts), max(1, length(menu.visible)) + 6)
    input = Tachikoma.Rect(inner.x, inner.y, inner.width, min(inner.height, 1))
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height >= 3); v=:bottom)
    detailheight, gap = clamp(inner.height - 4, 0, 2), Int(inner.height >= 7)
    rows = Tachikoma.margin(inner; top=input.height + gap, bottom=footer.height + detailheight + gap)
    drawpreferenceinput!(menu.search, input, buffer)
    drawpreferencelist!(menu.list, rows, buffer)
    muted = Tachikoma.tstyle(:text_dim)
    isempty(menu.visible) && preferenceline!(buffer, rows, "No matching settings", muted)
    detail = Tachikoma.Rect(inner.x, footer.y - detailheight, inner.width, detailheight)
    if detail.height > 0 && !isempty(menu.visible)
        description = isempty(menu.message) ? currentpreference(menu).detail : menu.message
        style = Tachikoma.tstyle(isempty(menu.message) ? :text : :warning)
        Tachikoma.render(Tachikoma.Paragraph(description; style, wrap=Tachikoma.word_wrap), detail, buffer)
    end
    preferenceline!(buffer, footer, hint, muted)
end

function drawsettings!(menu, area, buffer, input::Tachikoma.TextInput)
    row = currentpreference(menu)
    hint = "Enter Apply   Esc Back"
    title = "Settings / $(row.label)"
    inner = preferencepanel(buffer, area, title, max(textwidth(title), textwidth(row.detail)), 5)
    field = Tachikoma.Rect(inner.x, inner.y, inner.width, min(inner.height, 2))
    drawpreferenceinput!(input, field, buffer)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height > field.height); v=:bottom)
    detail = Tachikoma.margin(inner; top=field.height, bottom=footer.height)
    muted = Tachikoma.tstyle(:text_dim)
    Tachikoma.render(Tachikoma.Paragraph(row.detail; style=muted, wrap=Tachikoma.word_wrap), detail, buffer)
    preferenceline!(buffer, footer, hint, muted)
end

function drawsettings!(menu, area, buffer, list::Tachikoma.SelectableList)
    hint = "↑↓ Move   Enter Apply   Esc Back"
    title = "Settings / $(currentpreference(menu).label)"
    inner = preferencepanel(buffer, area, title, textwidth(hint), length(list.items) + 2)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height > 1); v=:bottom)
    drawpreferencelist!(list, Tachikoma.margin(inner; bottom=footer.height), buffer)
    preferenceline!(buffer, footer, hint, Tachikoma.tstyle(:text_dim))
end
