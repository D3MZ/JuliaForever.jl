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
        Preference(:model, :model, "Model", "Choose an advertised $(providerlabel(Val(model.protocol))) model or enter a model ID.", model.model),
        Preference(:fast, :model, "Fast model", "Run summaries and tool labels with this model on the same provider.", fast.model),
        Preference(:appearance, :theme, "Theme", "Preview a palette before applying it.", palette(settings)),
        Preference(:skills, :selected, "Skills", "Choose which discovered skills to load for new runs.", join(settings.skills.selected, ", ")),
        Preference(:skills, :roots, "Skill roots", "Directories to search for SKILL.md. Separate paths with '$(skillseparator())'.", join(settings.skills.roots, skillseparator())),
        Preference(:tool_results, :inline_bytes, "Inline tool result bytes", "Larger Julia tool results are passed by reference. Blank means unlimited.", resultbudget(settings)),
        Preference(:limits, :turns, "Turn limit", "Stop inference at this many model replies in history. Blank means unlimited.", limitcaption(settings.limits.turns)),
        Preference(:limits, :tokens, "Token limit", "Stop inference at this many input + output tokens in history. Blank means unlimited.", limitcaption(settings.limits.tokens)),
        Preference(:codex, :enabled, "Codex media", "Enable images, dictation, and live voice. Restart to apply.", codexcaption(codexmode(settings))),
    ]
    if supportsreasoning(model)
        insert!(rows, 2, Preference(:model, :thinking, "Thinking", "Reasoning effort for the model. Blank uses the provider default.", model.thinking))
        isempty(fast.model) || insert!(rows, 4, Preference(:fast, :thinking, "Fast thinking", "Reasoning effort for the Fast model. Blank uses the provider default.", fast.thinking))
    end
    Val(model.protocol) isa ChatGPT && push!(rows, Preference(:model, :cache_affinity, "Prompt cache affinity", "Keep ChatGPT requests on a stable prompt cache route.", model.cache_affinity))
    append!(rows, preferences(:read, get(settings, :read, nothing), (
        (:max_lines, "Read max lines", "Maximum text lines returned per read."),
        (:max_bytes, "Read max bytes", "Maximum text bytes returned per read."),
        (:image_width, "Read image width", "Maximum image width in pixels."),
        (:image_height, "Read image height", "Maximum image height in pixels."),
        (:image_base64_bytes, "Read image bytes", "Maximum base64 image bytes returned per read."),
    )))
    append!(rows, preferences(:intro, get(settings, :intro, nothing), (
        (:enabled, "Startup intro", "Show the JF title before chat. Restart to apply."),
        (:motion, "Intro motion", "Animate the title and blink the start prompt. Restart to apply."),
    )))
    append!(rows, preferences(:web, get(settings, :web, nothing), (
        (:enabled, "Local web on startup", "Start a loopback web UI with the terminal. Restart to apply."),
        (:port, "Local web port", "Loopback port for the terminal; 0 picks a free port. Restart to apply."),
    )))
    append!(rows, preferences(:cloudflare, get(settings, :cloudflare, nothing), (
        (:enabled, "Cloudflare Tunnel", "Add an HTTPS sign-in link to local web when cloudflared is available. Restart to apply."),
        (:executable, "Cloudflare command", "Name or path of the cloudflared executable. Restart to apply."),
    )))
    rows
end

preferencecaption(value) = string(value)
preferencecaption(value::Bool) = value ? "On" : "Off"
preferencecaption(value::String) = isempty(value) ? "—" : filter(isprint, value)
preferencecaption(::Nothing) = "Unlimited"
preferencecaption(theme::Tachikoma.Theme) = themelabel(theme)
preferencecaption(row::Preference) = preferencecaption(row, Val(row.key))
preferencecaption(row, ::Val) = preferencecaption(row.value)
preferencecaption(row, ::Val{:model}) = row.section === :fast ? modelcaption(row.value) : preferencecaption(row.value)
preferencecaption(row, ::Val{:thinking}) = thinkingcaption(row.value)
preferencecaption(row, ::Val{:port}) = iszero(row.value) ? "Auto" : preferencecaption(row.value)
preferencecaption(row, ::Val{:selected}) = isempty(row.value) ? "None" : preferencecaption(row.value)
codexcaption(value::Bool) = preferencecaption(value)
codexcaption(value) = "Auto"
limitcaption(value::Int) = value
limitcaption(value) = isfinite(value) ? string(value) : nothing
skillseparator() = Sys.iswindows() ? ';' : ':'

struct SkillSelection
    selected::Set{String}
end

caption(::SkillSelection) = "Skills"
emptychoices(::SkillSelection) = "No matching skills"
function choices(kind::SkillSelection, source, query)
    needle = lowercase(query)
    [Tachikoma.ListItem(name, Tachikoma.RESET; prefix=name in kind.selected ? "☑ " : "☐ ") for name in source if occursin(needle, lowercase(name))]
end

function skillpicker(settings)
    paths = skillpaths(settings.skills.roots)
    names = Set(skillname(path) for path in paths)
    selected = Set{String}(settings.skills.selected)
    message = isempty(names) ? "No skills found. Set Skill roots first." : ""
    ChoicePicker(SkillSelection(selected), sort!(collect(union(names, selected))); message)
end

function toggle!(picker::ChoicePicker{SkillSelection}, name::String)
    selected = picker.kind.selected
    name in selected ? delete!(selected, name) : push!(selected, name)
    filterchoices!(picker; selected=name, offset=picker.list.offset)
end
toggle!(picker::ChoicePicker{SkillSelection}, ::Nothing) = nothing

mutable struct SettingsPicker
    rows::Vector{Preference}
    visible::Vector{Int}
    list::Tachikoma.SelectableList
    search::Tachikoma.TextInput
    editor::Union{Nothing,Tachikoma.TextInput,Tachikoma.DropDown,ThemePicker,ChoicePicker{ModelSelection},ChoicePicker{SkillSelection}}
    apply::Tachikoma.Button{Tachikoma.BracketButton}
    pressed::Union{Nothing,CellPoint}
    message::String
end

function SettingsPicker(settings, query="")
    menu = SettingsPicker(preferences(settings), Int[], Tachikoma.SelectableList(Tachikoma.ListItem[]; focused=true), Tachikoma.TextInput(; text=String(query), label="Filter  "), nothing, Tachikoma.Button("Apply"), nothing, "")
    filtersettings!(menu)
    menu
end

preview(menu::SettingsPicker, theme) = preview(menu.editor, theme)
preview(::Union{Tachikoma.TextInput,Tachikoma.DropDown}, theme) = theme
function acceptmodels!(model, menu::SettingsPicker, lookup)
    editor = menu.editor
    acceptmodels!(model, editor, lookup)
    if editor isa Tachikoma.TextInput && lookup.route == modelroute(terminalsettings(model.submit))
        row = currentpreference(menu)
        row.key === :thinking && Tachikoma.text(editor) == row.value && (menu.editor = thinkingoptions(model, row))
    end
end

function matches(row::Preference, words)
    key = replace("$(row.section) $(row.key)", '_' => ' ') * (row.key === :model ? " models" : "")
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
editpreference!(model, menu, row, ::Val{:model}, value::String) = menu.editor = modelpicker(model, row.section)
editpreference!(model, menu, row, ::Val{:selected}, value::String) = menu.editor = skillpicker(terminalsettings(model.submit))
editpreference!(model, menu, row, ::Val{:enabled}, value::String) = menu.editor = preferenceoptions(["Auto", "On", "Off"], value)
editpreference!(model, menu, row, ::Val{:thinking}, level::String) = menu.editor = thinkingoptions(model, row)
editpreference!(model, menu, row, ::Val, value) = menu.editor = Tachikoma.TextInput(; text=value === nothing ? "" : filter(isprint, string(value)))

function thinkingoptions(model, row)
    entry = selectedmodel(model, row.section)
    entry.efforts === nothing && return Tachikoma.TextInput(; text=row.value)
    levels = thinkinglevels(entry)
    levels[1] = isempty(entry.default) ? "Provider default" : "Provider default ($(entry.default))"
    preferenceoptions(levels, isempty(row.value) ? first(levels) : row.value)
end

function preferenceoptions(choices, value)
    list = Tachikoma.DropDown(choices; selected=something(findfirst(==(value), choices), 1))
    Tachikoma.handle_key!(list, Tachikoma.KeyEvent(:enter))
    list
end

function choose!(model, menu::SettingsPicker, ::Nothing)
    if !isempty(menu.visible)
        row = currentpreference(menu)
        menu.message = ""
        editpreference!(model, menu, row, Val(row.key), row.value)
    end
end

choose!(model, menu::SettingsPicker, input::Tachikoma.TextInput) = applypreference!(model, menu, parsepreference(currentpreference(menu), strip(Tachikoma.text(input))))
choose!(model, menu::SettingsPicker, picker::ChoicePicker{SkillSelection}) = applypreference!(model, menu, Tuple(sort!(collect(picker.kind.selected))))
function choose!(model, menu::SettingsPicker, picker::ChoicePicker{ModelSelection})
    choice = selectedchoice(picker)
    if choice !== nothing
        message = savemodel!(model, picker.kind, choice)
        refreshsettings!(model, menu, message == "$(modellabel(picker.kind.slot)): $(modelcaption(choice))" ? "" : message)
    end
end

function choose!(model, menu::SettingsPicker, list::Tachikoma.DropDown)
    opened = list.open
    Tachikoma.handle_key!(list, Tachikoma.KeyEvent(:enter))
    opened && applypreference!(model, menu, parsepreference(currentpreference(menu), Tachikoma.value(list)))
end
function choose!(model, menu::SettingsPicker, picker::ThemePicker)
    theme = preview(picker)
    selecttheme!(model, theme)
    status = savetheme(model.submit, theme)
    refreshsettings!(model, menu, status == themestatus(theme) ? "" : status)
end

parsepreference(row, text) = parsepreference(row, Val(row.key), row.value, text)
parsepreference(row, ::Val, value, text) = String(text)
function parsepreference(row, ::Val{:thinking}, current::String, text)
    (isempty(text) || startswith(text, "Provider default")) && return ""
    ismodelid(text) ? String(text) : InvalidCommand("Enter a thinking effort or leave blank for the provider default.")
end
parsepreference(row, ::Val{:enabled}, current::String, text) = text == "Auto" ? "auto" : text == "On"
parsepreference(row, ::Val{:executable}, current::String, text) = isempty(text) ? InvalidCommand("Enter the cloudflared command or path.") : String(text)
function parsepreference(row, ::Val{:roots}, current::String, text)
    roots = Tuple(unique(expanduser.(strip.(split(text, skillseparator(); keepempty=false)))))
    invalid = findfirst(!isdir, roots)
    invalid === nothing ? roots : InvalidCommand("Not a directory: $(roots[invalid])")
end

preferencebounds(::Val) = 1:typemax(Int)
preferencebounds(::Val{:port}) = 0:65535
preferencebounds(::Val{:max_bytes}) = 1:(typemax(Int) - 1)
preferencebounds(::Union{Val{:inline_bytes},Val{:turns},Val{:tokens}}) = 0:typemax(Int)
parsepreference(row, key::Val, current::Union{Int,Nothing}, text) = parsecount(key, text)
parsepreference(row, key::Union{Val{:turns},Val{:tokens}}, current::String, text) = parsecount(key, text)
unbounded(text) = isempty(text) || lowercase(text) == "unlimited"

parsecount(key::Val, text) = parsecount(preferencebounds(key), text)
parsecount(key::Union{Val{:turns},Val{:tokens}}, text) = unbounded(text) ? Inf : parsecount(preferencebounds(key), text)
parsecount(key::Val{:inline_bytes}, text) = unbounded(text) ? "unlimited" : parsecount(preferencebounds(key), text)
function parsecount(bounds::AbstractUnitRange, text)
    value = tryparse(Int, text)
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
    if event.char == ' ' && menu.editor isa ChoicePicker{SkillSelection}
        event.action !== Tachikoma.key_repeat && toggle!(menu.editor, selectedchoice(menu.editor))
    elseif event.char == ' ' && (menu.editor isa Tachikoma.DropDown || (menu.editor === nothing && isempty(menu.search.buffer)))
        event.action !== Tachikoma.key_repeat && choose!(model, menu, menu.editor)
    else
        settingsedit!(menu, menu.editor, event)
    end
end

function settingsedit!(menu, ::Nothing, event)
    if Tachikoma.handle_key!(menu.list, event)
        menu.message = ""
    elseif editinput!(menu.search, event)
        menu.message = ""
        filtersettings!(menu)
    end
end
settingsedit!(menu, picker::ChoicePicker, event) = choicekey!(picker, event)
settingsedit!(menu, input::Tachikoma.TextInput, event) = editinput!(input, event)
settingsedit!(menu, list::Tachikoma.DropDown, event) = Tachikoma.handle_key!(list, event)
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
    insertdraft!(menu.search, text)
    filtersettings!(menu)
end
pastesetting!(menu, input::Tachikoma.TextInput, text) = insertdraft!(input, text)
pastesetting!(menu, picker::ChoicePicker, text) = pasteinto!(nothing, picker, text)
pastesetting!(menu, editor, text) = nothing

function insertdraft!(input::Tachikoma.TextInput, text)
    chars = collect(filter(isprint, replace(text, r"[\r\n\t]+" => " ")))
    splice!(input.buffer, (input.cursor + 1):input.cursor, chars)
    input.cursor += length(chars)
    input.error_msg = ""
end
dispatchmouse!(model, menu::SettingsPicker, event) = !(event.shift || event.alt || event.ctrl) && settingsmouse!(model, menu, menu.editor, event)
settingsmouse!(model, menu, ::Nothing, event) = Tachikoma.handle_mouse!(menu.search, event) || clicksetting!(model, menu, menu.list, event)
settingsmouse!(model, menu, input::Tachikoma.TextInput, event) = Tachikoma.handle_mouse!(input, event) || (Tachikoma.handle_mouse!(menu.apply, event) && choose!(model, menu, input))
settingsmouse!(model, menu, picker::ThemePicker, event) = clicksetting!(model, menu, picker.list, event)
settingsmouse!(model, menu, picker::ChoicePicker{ModelSelection}, event) = Tachikoma.handle_mouse!(picker.input, event) || (clickselect!(picker, picker.list, event) && choose!(model, menu, picker))
function settingsmouse!(model, menu, picker::ChoicePicker{SkillSelection}, event)
    if Tachikoma.handle_mouse!(menu.apply, event)
        choose!(model, menu, picker)
        true
    else
        Tachikoma.handle_mouse!(picker.input, event) || (clickselect!(picker, picker.list, event) && toggle!(picker, selectedchoice(picker)))
    end
end

function settingsmouse!(model, menu, list::Tachikoma.DropDown, event)
    opened = list.open
    used = Tachikoma.handle_mouse!(list, event)
    opened && !list.open && applypreference!(model, menu, parsepreference(currentpreference(menu), Tachikoma.value(list)))
    used
end

clicksetting!(model, menu, list, event) = clickselect!(menu, list, event) && choose!(model, menu, menu.editor)

function preferencepanel(buffer, area, title, width, height)
    box = Tachikoma.center(area, max(width + 4, textwidth(title) + 6), min(height + 4, max(1, area.height - 2)))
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

function preferencefooter!(buffer, footer, hint, button::Nothing)
    preferenceline!(buffer, footer, hint, Tachikoma.tstyle(:text_dim))
end

function preferencefooter!(buffer, footer, hint, button::Tachikoma.Button)
    width = Tachikoma.intrinsic_size(button)[1]
    if footer.height > 0 && footer.width >= width
        area = Tachikoma.anchor(footer, width, footer.height; h=:right)
        button.button_style = Tachikoma.ButtonStyle(; normal=Tachikoma.tstyle(:primary))
        Tachikoma.render(button, area, buffer)
        footer = Tachikoma.margin(footer; right=width + 1)
    end
    preferencefooter!(buffer, footer, hint, nothing)
end

function drawsettings!(menu, area, buffer)
    menu.apply.last_area = Tachikoma.Rect()
    drawsettings!(menu, area, buffer, menu.editor)
end
drawsettings!(menu, area, buffer, picker::ThemePicker) = drawthemes!(picker, area, buffer)
drawsettings!(menu, area, buffer, picker::ChoicePicker{ModelSelection}) = drawchoice!(picker, area, buffer; title="Settings / $(caption(picker.kind))", hint="↑↓ Move   Enter Apply   Esc Back")
drawsettings!(menu, area, buffer, picker::ChoicePicker{SkillSelection}) = drawchoice!(picker, area, buffer; title="Settings / Skills", hint="↑↓ Move   Space Toggle   Enter Apply   Esc Back", apply=menu.apply)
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
    inner = preferencepanel(buffer, area, title, max(textwidth(title), textwidth(row.detail), textwidth(hint) + Tachikoma.intrinsic_size(menu.apply)[1] + 2), 5)
    field = Tachikoma.Rect(inner.x, inner.y, inner.width, min(inner.height, 2))
    drawpreferenceinput!(input, field, buffer)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height > field.height); v=:bottom)
    detail = Tachikoma.margin(inner; top=field.height, bottom=footer.height)
    muted = Tachikoma.tstyle(:text_dim)
    Tachikoma.render(Tachikoma.Paragraph(row.detail; style=muted, wrap=Tachikoma.word_wrap), detail, buffer)
    preferencefooter!(buffer, footer, hint, menu.apply)
end

function drawsettings!(menu, area, buffer, list::Tachikoma.DropDown)
    hint = "↑↓ Move   Enter Apply   Esc Back"
    title = "Settings / $(currentpreference(menu).label)"
    inner = preferencepanel(buffer, area, title, max(textwidth(title), textwidth(hint)), length(list.items) + 2)
    footer = Tachikoma.anchor(inner, inner.width, Int(inner.height > 1); v=:bottom)
    rows = Tachikoma.margin(inner; bottom=footer.height)
    list.style = Tachikoma.tstyle(:text)
    list.selected_style = Tachikoma.tstyle(:primary)
    list.focused_style = Tachikoma.tstyle(:primary; bold=true)
    list.max_visible = max(1, rows.height - 1)
    list.offset = min(list.offset, max(0, length(list.items) - list.max_visible))
    list.last_area = Tachikoma.Rect()
    Tachikoma.render(list, rows, buffer)
    preferenceline!(buffer, footer, hint, Tachikoma.tstyle(:text_dim))
end
