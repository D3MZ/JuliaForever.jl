struct Preference
    section::Symbol
    key::Symbol
    label::String
    detail::String
    value::Union{String,Bool,Int,Nothing,Theme}
end

preferences(section, ::Nothing, fields) = ()
preferences(section, values, fields) = (Preference(section, key, label, detail * (section === :read ? "" : " Restart to apply."), getproperty(values, key)) for (key, label, detail) in fields)

const PREFERENCE_FIELDS = (
    :read => ((key, "Read " * replace(string(key), '_' => ' '), "Maximum $unit per read.") for (key, unit) in (
        (:max_lines, "text lines"), (:max_bytes, "text bytes"),
        (:image_width, "image width in pixels"), (:image_height, "image height in pixels"),
        (:image_base64_bytes, "base64 image bytes"),
    )),
    :intro => (
        (:enabled, "Startup intro", "JF title before chat."),
        (:motion, "Intro motion", "Animated title and blinking prompt."),
    ),
    :web => (
        (:enabled, "Local web", "Loopback UI at startup."),
        (:port, "Local web port", "Loopback port; 0 selects a free port."),
    ),
    :cloudflare => (
        (:enabled, "Cloudflare Tunnel", "HTTPS sign-in via cloudflared."),
        (:executable, "Cloudflare command", "cloudflared executable name or path."),
    ),
)

function preferences(settings)
    model, fast = settings.model, fastsettings(settings)
    rows = Preference[
        Preference(:model, :model, "Model", "Advertised $(providerlabel(Val(model.protocol))) models or a model ID.", model.model),
        Preference(:fast, :model, "Fast model", "Summaries and tool labels; same provider.", fast.model),
        Preference(:appearance, :theme, "Theme", "Preview before applying.", palette(settings)),
        Preference(:skills, :selected, "Skills", "Discovered skills loaded for new runs.", join(settings.skills.selected, ", ")),
        Preference(:skills, :roots, "Skill roots", "Directories with SKILL.md; separate with '$(skillseparator())'.", join(settings.skills.roots, skillseparator())),
        Preference(:tool_results, :inline_bytes, "Inline tool result bytes", "Larger Julia results use references. Blank: unlimited.", resultbudget(settings)),
        Preference(:limits, :turns, "Turn limit", "Maximum model replies in history. Blank: unlimited.", limitcaption(settings.limits.turns)),
        Preference(:limits, :tokens, "Token limit", "Maximum input + output tokens in history. Blank: unlimited.", limitcaption(settings.limits.tokens)),
        Preference(:codex, :enabled, "Codex media", "Images, dictation, live voice. Restart to apply.", codexcaption(codexmode(settings))),
    ]
    if supportsreasoning(model)
        insert!(rows, 2, Preference(:model, :thinking, "Thinking", "Reasoning effort. Default: provider choice.", model.thinking))
        isempty(fast.model) || insert!(rows, 4, Preference(:fast, :thinking, "Fast thinking", "Reasoning effort when Fast model is enabled.", fast.thinking))
    end
    Val(model.protocol) isa ChatGPT && push!(rows, Preference(:model, :cache_affinity, "Prompt cache affinity", "Stable ChatGPT prompt cache route.", model.cache_affinity))
    for (section, fields) in PREFERENCE_FIELDS
        append!(rows, preferences(section, get(settings, section, nothing), fields))
    end
    rows
end

caption(value) = string(value)
caption(value::Bool) = value ? "On" : "Off"
caption(value::String) = isempty(value) ? "—" : filter(isprint, value)
caption(::Nothing) = "Unlimited"
caption(theme::Theme) = themelabel(theme)
caption(row::Preference) = caption(row, Val(row.key))
caption(row, ::Val) = caption(row.value)
caption(row, ::Val{:model}) = row.section === :fast ? modelcaption(row.value) : caption(row.value)
caption(row, ::Val{:thinking}) = thinkingcaption(row.value)
caption(row, ::Val{:port}) = iszero(row.value) ? "Auto" : caption(row.value)
caption(row, ::Val{:selected}) = isempty(row.value) ? "None" : caption(row.value)
codexcaption(value::Bool) = caption(value)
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
    [ListItem(name, RESET; prefix=name in kind.selected ? "☑ " : "☐ ") for name in source if occursin(needle, lowercase(name))]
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
toggle!(picker::ChoicePicker{SkillSelection}, ::Nothing) = picker

mutable struct SettingsPicker
    rows::Vector{Preference}
    visible::Vector{Int}
    list::SelectableList
    search::TextInput
    editor::Union{Nothing,TextInput,SelectableList,ThemePicker,ChoicePicker{ModelSelection},ChoicePicker{SkillSelection}}
    apply::Button{BracketButton}
    pressed::Union{Nothing,CellPoint}
    message::String
end

function SettingsPicker(settings, query="")
    menu = SettingsPicker(preferences(settings), Int[], SelectableList(ListItem[]; focused=true), TextInput(; text=String(query), label="Filter  "), nothing, Button("Apply"), nothing, "")
    filtersettings!(menu)
    menu
end

preview(menu::SettingsPicker, theme) = preview(menu.editor, theme)
preview(::Union{TextInput,SelectableList}, theme) = theme
function acceptmodels!(model, menu::SettingsPicker, lookup)
    editor = menu.editor
    acceptmodels!(model, editor, lookup)
    if editor isa TextInput && lookup.route == modelroute(terminalsettings(model.submit))
        row = selected(menu)
        row.key === :thinking && text(editor) == row.value && (menu.editor = thinkingoptions(model, row))
    end
    menu
end

function matches(row::Preference, words)
    key = replace("$(row.section) $(row.key)", '_' => ' ') * (row.key === :model ? " models" : "")
    label = lowercase(row.label * " " * key)
    all(word -> occursin(word, label), words)
end

function filtersettings!(menu; selected=1, offset=0)
    words = split(replace(lowercase(text(menu.search)), r"[._-]" => " "))
    menu.visible = findall(row -> matches(row, words), menu.rows)
    width = maximum(row -> textwidth(row.label), menu.rows)
    menu.list.items = [ListItem(rpad(row.label, width) * "  " * caption(row), RESET) for row in @view menu.rows[menu.visible]]
    menu.list.offset = offset
    menu.list.last_area = Rect()
    set_value!(menu.list, selected)
    menu
end

selected(menu::SettingsPicker) = menu.rows[menu.visible[value(menu.list)]]

function refreshsettings!(model, menu, message)
    menu.rows = preferences(terminalsettings(model.submit))
    filtersettings!(menu; selected=value(menu.list), offset=menu.list.offset)
    menu.editor = nothing
    menu.message = strip(message)
end

savepreference(callback::HostSubmission, row, value) = setpreferences!(callback.x, (; row.section => (; row.key => value)), "")

applypreference!(model, menu, result::InvalidCommand) = menu.editor.error_msg = result.message

function applypreference!(model, menu, value)
    row = selected(menu)
    message = isequal(value, row.value) ? "" : savepreference(model.submit, row, value)
    refreshsettings!(model, menu, message)
end

edit!(model, menu, ::Val, value::Bool) = applypreference!(model, menu, !value)

edit!(model, menu, ::Val, theme::Theme) = menu.editor = ThemePicker(theme)
edit!(model, menu, ::Val{:model}, value::String) = menu.editor = modelpicker(model, selected(menu).section)
edit!(model, menu, ::Val{:selected}, value::String) = menu.editor = skillpicker(terminalsettings(model.submit))
edit!(model, menu, ::Val{:enabled}, value::String) = menu.editor = preferenceoptions(["Auto", "On", "Off"], value)
edit!(model, menu, ::Val{:thinking}, level::String) = menu.editor = thinkingoptions(model, selected(menu))
edit!(model, menu, ::Val, value) = menu.editor = TextInput(; text=value === nothing ? "" : filter(isprint, string(value)))

function thinkingoptions(model, row)
    entry = selectedmodel(model, row.section)
    entry.efforts === nothing && return TextInput(; text=row.value)
    levels = thinkinglevels(entry)
    levels[1] = isempty(entry.default) ? "Provider default" : "Provider default ($(entry.default))"
    preferenceoptions(levels, isempty(row.value) ? first(levels) : row.value)
end

preferenceoptions(choices, value) = SelectableList([ListItem(choice, RESET) for choice in choices]; selected=something(findfirst(==(value), choices), 1), focused=true)

function choose!(model, menu::SettingsPicker, ::Nothing)
    if !isempty(menu.visible)
        row = selected(menu)
        menu.message = ""
        edit!(model, menu, Val(row.key), row.value)
    end
    menu
end

choose!(model, menu::SettingsPicker, input::TextInput) = applypreference!(model, menu, parsepreference(selected(menu), strip(text(input))))
choose!(model, menu::SettingsPicker, picker::ChoicePicker{SkillSelection}) = applypreference!(model, menu, Tuple(sort!(collect(picker.kind.selected))))
function choose!(model, menu::SettingsPicker, picker::ChoicePicker{ModelSelection})
    choice = selected(picker)
    if choice !== nothing
        message = savemodel!(model, picker.kind, choice)
        refreshsettings!(model, menu, message == modelmessage(picker.kind.slot, choice) ? "" : message)
    end
    menu
end

choose!(model, menu::SettingsPicker, list::SelectableList) = applypreference!(model, menu, parsepreference(selected(menu), selected(list)))
function choose!(model, menu::SettingsPicker, picker::ThemePicker)
    theme = preview(picker)
    selecttheme!(model, theme)
    status = savetheme(model.submit, theme)
    refreshsettings!(model, menu, status == themestatus(theme) ? "" : status)
end

parsepreference(row, text) = parsepreference(Val(row.key), row.value, text)
parsepreference(::Val, value, text) = String(text)
function parsepreference(::Val{:thinking}, current::String, text)
    (isempty(text) || startswith(text, "Provider default")) && return ""
    ismodelid(text) ? String(text) : InvalidCommand("Enter a thinking effort or leave blank for the provider default.")
end
parsepreference(::Val{:enabled}, current::String, text) = text == "Auto" ? "auto" : text == "On"
parsepreference(::Val{:executable}, current::String, text) = isempty(text) ? InvalidCommand("Enter the cloudflared command or path.") : String(text)
function parsepreference(::Val{:roots}, current::String, text)
    roots = Tuple(unique(expanduser.(strip.(split(text, skillseparator(); keepempty=false)))))
    invalid = findfirst(!isdir, roots)
    invalid === nothing ? roots : InvalidCommand("Not a directory: $(roots[invalid])")
end

preferencebounds(::Val) = 1:typemax(Int)
preferencebounds(::Val{:port}) = 0:65535
preferencebounds(::Val{:max_bytes}) = 1:(typemax(Int) - 1)
preferencebounds(::Union{Val{:inline_bytes},Val{:turns},Val{:tokens}}) = 0:typemax(Int)
parsepreference(key::Val, current::Union{Int,Nothing}, text) = parsecount(key, text)
parsepreference(key::Union{Val{:turns},Val{:tokens}}, current::String, text) = parsecount(key, text)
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
back!(model, menu::SettingsPicker, editor) = (menu.editor = nothing; menu)

function dispatchkey!(model, menu::SettingsPicker, event)
    menu.pressed = nothing
    settingskey!(model, menu, event, Val(event.key))
end
settingskey!(model, menu, event, ::Val) = edit!(menu, menu.editor, event)
settingskey!(model, menu, event, ::Union{Val{:escape},Val{:ctrl_c}}) = event.action !== key_repeat && back!(model, menu, menu.editor)
settingskey!(model, menu, event, ::Union{Val{:enter},Val{:kp_enter}}) = event.action !== key_repeat && choose!(model, menu, menu.editor)
function settingskey!(model, menu, event, ::Val{:char})
    if event.char == ' ' && menu.editor isa ChoicePicker{SkillSelection}
        event.action !== key_repeat && toggle!(menu.editor, selected(menu.editor))
    elseif event.char == ' ' && (menu.editor isa SelectableList || (menu.editor === nothing && isempty(menu.search.buffer)))
        event.action !== key_repeat && choose!(model, menu, menu.editor)
    else
        edit!(menu, menu.editor, event)
    end
end

function edit!(menu, ::Nothing, event)
    if handle_key!(menu.list, event)
        menu.message = ""
    elseif edit!(menu.search, event)
        menu.message = ""
        filtersettings!(menu)
    end
    menu
end
edit!(menu, editor, event) = edit!(editor, event)
edit!(list::SelectableList, event) = handle_key!(list, event)
edit!(menu, picker::ThemePicker, event) = event.key in (:tab, :backtab) ? (event.action !== key_repeat && (menu.editor = pick(picker, Val(event.key)))) : handle_key!(picker.list, event)

function edit!(input::TextInput, event)
    if event.key === :ctrl && event.char == 'u'
        changed = !isempty(input.buffer)
        clear!(input)
        input.error_msg = ""
        changed
    elseif handle_key!(input, event)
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
pastesetting!(menu, input::TextInput, text) = insertdraft!(input, text)
pastesetting!(menu, picker::ChoicePicker, text) = pasteinto!(nothing, picker, text)
pastesetting!(menu, editor, text) = menu

function insertdraft!(input::TextInput, text)
    chars = collect(filter(isprint, replace(text, r"[\r\n\t]+" => " ")))
    splice!(input.buffer, (input.cursor + 1):input.cursor, chars)
    input.cursor += length(chars)
    input.error_msg = ""
end
dispatchmouse!(model, menu::SettingsPicker, event) = !(event.shift || event.alt || event.ctrl) && settingsmouse!(model, menu, menu.editor, event)
settingsmouse!(model, menu, ::Nothing, event) = handle_mouse!(menu.search, event) || clicksetting!(model, menu, menu.list, event)
settingsmouse!(model, menu, input::TextInput, event) = handle_mouse!(input, event) || (handle_mouse!(menu.apply, event) && choose!(model, menu, input))
settingsmouse!(model, menu, picker::ThemePicker, event) = clicksetting!(model, menu, picker.list, event)
settingsmouse!(model, menu, picker::ChoicePicker{ModelSelection}, event) = handle_mouse!(picker.input, event) || (clickselect!(picker, picker.list, event) && choose!(model, menu, picker))
function settingsmouse!(model, menu, picker::ChoicePicker{SkillSelection}, event)
    if handle_mouse!(menu.apply, event)
        choose!(model, menu, picker)
        true
    else
        handle_mouse!(picker.input, event) || (clickselect!(picker, picker.list, event) && toggle!(picker, selected(picker)))
    end
end

settingsmouse!(model, menu, list::SelectableList, event) = clicksetting!(model, menu, list, event)

clicksetting!(model, menu, list, event) = clickselect!(menu, list, event) && choose!(model, menu, menu.editor)

function preferencepanel(buffer, area, title, width, height)
    box = center(area, max(width + 4, textwidth(title) + 6), min(height + 4, max(1, area.height - 2)))
    block = Block(; title=truncate_to_width(title, box.width - 6; ellipsis=""))
    margin(render(block, box, buffer); left=1, right=1, top=1, bottom=1)
end

function preferenceline!(buffer, area, text, style)
    area.height > 0 && set_string!(buffer, area.x, area.y, text, style, area)
    buffer
end

function draw!(input::TextInput, area, buffer::Buffer)
    input.style = tstyle(:text)
    input.label_style = tstyle(:text_dim)
    input.cursor_style = Style(; fg=theme().bg, bg=tstyle(:primary).fg)
    input.error_style = tstyle(:error)
    if area.width > textwidth(input.label) && area.height > 0
        render(input, area, buffer)
    else
        input.last_area = Rect()
    end
    buffer
end

function draw!(list::SelectableList, area, buffer::Buffer)
    list.highlight_style = tstyle(:primary; bold=true)
    list.offset = min(list.offset, max(0, length(list.items) - area.height))
    list.last_area = Rect()
    render(list, area, buffer)
    buffer
end

function drawfiltered!(buffer, area, input, list, empty; details=0, spaced=false)
    field = anchor(area, area.width, min(area.height, 1); v=:top)
    footer = anchor(area, area.width, Int(area.height >= 3); v=:bottom)
    height = min(details, max(0, area.height - 3 - spaced))
    gap = Int(spaced && area.height >= 7)
    info = Rect(area.x, footer.y - height, area.width, height)
    rows = margin(area; top=field.height + gap, bottom=footer.height + height + gap)
    draw!(input, field, buffer)
    draw!(list, rows, buffer)
    isempty(list.items) && preferenceline!(buffer, rows, empty, tstyle(:text_dim))
    (info, footer)
end

preferencefooter!(buffer, footer, hint, button::Nothing) = preferenceline!(buffer, footer, hint, tstyle(:text_dim))

function preferencefooter!(buffer, footer, hint, button::Button)
    width = intrinsic_size(button)[1]
    if footer.height > 0 && footer.width >= width
        area = anchor(footer, width, footer.height; h=:right)
        button.button_style = ButtonStyle(; normal=tstyle(:primary))
        render(button, area, buffer)
        footer = margin(footer; right=width + 1)
    end
    preferencefooter!(buffer, footer, hint, nothing)
end

function drawsettings!(menu, area, buffer)
    menu.apply.last_area = Rect()
    drawsettings!(menu, area, buffer, menu.editor)
end
drawsettings!(menu, area, buffer, picker::ThemePicker) = drawthemes!(picker, area, buffer)
drawsettings!(menu, area, buffer, picker::ChoicePicker{ModelSelection}) = drawchoice!(picker, area, buffer; title="Settings / $(caption(picker.kind))", hint="↑↓ Move   Enter Apply   Esc Back")
drawsettings!(menu, area, buffer, picker::ChoicePicker{SkillSelection}) = drawchoice!(picker, area, buffer; title="Settings / Skills", hint="↑↓ Move   Space Toggle   Enter Apply   Esc Back", apply=menu.apply)
function drawsettings!(menu, area, buffer, ::Nothing)
    shortcuts = "↑↓ Move   PgUp/PgDn Jump   Enter/Space Edit   Esc Close"
    hint = isempty(menu.search.buffer) ? shortcuts : "↑↓ Move   PgUp/PgDn Jump   Enter Edit   Esc Close"
    inner = preferencepanel(buffer, area, "Settings", textwidth(shortcuts), max(1, length(menu.visible)) + 6)
    detail, footer = drawfiltered!(buffer, inner, menu.search, menu.list, "No matching settings"; details=2, spaced=true)
    if detail.height > 0 && !isempty(menu.visible)
        description = isempty(menu.message) ? selected(menu).detail : menu.message
        style = tstyle(isempty(menu.message) ? :text : :warning)
        render(Paragraph(description; style, wrap=word_wrap), detail, buffer)
    end
    preferenceline!(buffer, footer, hint, tstyle(:text_dim))
end

function drawsettings!(menu, area, buffer, input::TextInput)
    row = selected(menu)
    hint = "Enter Apply   Esc Back"
    title = "Settings / $(row.label)"
    inner = preferencepanel(buffer, area, title, max(textwidth(title), textwidth(row.detail), textwidth(hint) + intrinsic_size(menu.apply)[1] + 2), 5)
    field = Rect(inner.x, inner.y, inner.width, min(inner.height, 2))
    draw!(input, field, buffer)
    footer = anchor(inner, inner.width, Int(inner.height > field.height); v=:bottom)
    detail = margin(inner; top=field.height, bottom=footer.height)
    muted = tstyle(:text_dim)
    render(Paragraph(row.detail; style=muted, wrap=word_wrap), detail, buffer)
    preferencefooter!(buffer, footer, hint, menu.apply)
end

drawsettings!(menu, area, buffer, list::SelectableList) = draw!(list, area, buffer, "Settings / $(selected(menu).label)", "↑↓ Move   Enter Apply   Esc Back")

function draw!(list::SelectableList, area, buffer, title, hint)
    inner = preferencepanel(buffer, area, title, max(textwidth(title), textwidth(hint)), length(list.items) + 1)
    footer = anchor(inner, inner.width, Int(inner.height > 1); v=:bottom)
    rows = margin(inner; bottom=footer.height)
    draw!(list, rows, buffer)
    preferenceline!(buffer, footer, hint, tstyle(:text_dim))
end
