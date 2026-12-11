struct ThemePicker
    list::SelectableList
    light::Bool
end

function ThemePicker(theme::Theme)
    light = islight(theme)
    pack = themes(light)
    selected = something(findfirst(==(theme), pack), 1)
    items = [ListItem(themelabel(choice), RESET) for choice in pack]
    ThemePicker(SelectableList(items; selected, focused=true), light)
end

preview(::Nothing, theme) = theme
preview(picker::ThemePicker, _) = preview(picker)
preview(picker::ThemePicker) = themes(picker.light)[value(picker.list)]

pick(theme::Theme, name) = isempty(name) ? ThemePicker(theme) : something(findtheme(name), "Unknown theme. Run /themes to choose.")
pick(picker::ThemePicker, ::Val{:enter}) = preview(picker)
pick(picker::ThemePicker, ::Union{Val{:tab},Val{:backtab}}) = ThemePicker(first(themes(!picker.light)))

terminaltheme(callback) = theme()
terminaltheme(callback::HostSubmission) = palette(hoststate(callback.x).agent.settings)
savetheme(callback, theme) = themestatus(theme)
savetheme(callback::HostSubmission, theme) = settheme!(callback.x, theme)

function selecttheme!(model, theme)
    model.theme = theme
    for decoration in values(model.display.sessions)
        decoration.theme = nothing
    end
    model
end

function picker!(model, picker)
    reset!(model.pointer)
    model.input.focused = picker === nothing
    model.picker = picker
    focusweb!(model, model.web, false)
end

applytheme!(model, picker::ThemePicker) = picker!(model, picker)
applytheme!(model, status::AbstractString) = attach!(model, status)
function applytheme!(model, theme::Theme)
    selecttheme!(model, theme)
    attach!(model, savetheme(model.submit, theme))
    picker!(model, nothing)
end

drawthemes!(picker::ThemePicker, area, buffer) = draw!(picker.list, area, buffer, "Themes · $(themegroup(picker.light))", "↑↓ Preview · Tab $(themegroup(!picker.light)) · Enter Apply · Esc")

function withtheme(draw, theme)
    previous, light = Tachikoma.theme(), Tachikoma.light_mode()
    try
        set_theme!(theme)
        set_light_mode!(islight(theme))
        draw()
    finally
        set_theme!(previous)
        set_light_mode!(light)
    end
end

function backdrop!(frame::Frame, theme)
    (; buffer, gfx_regions) = frame
    visible = Tachikoma._filter_visible_gfx(gfx_regions, buffer)
    backdrop!(buffer.content, Style(; fg=theme.text, bg=theme.bg))
    for region in visible, row in region.row:(region.row + region.height - 1), col in region.col:(region.col + region.width - 1)
        set!(buffer, col, row, Cell())
    end
    frame
end
@noinline function backdrop!(cells::Vector{Cell}, base::Style)
    blank = Cell(' ', base)
    @inbounds for i in eachindex(cells)
        cell = cells[i]
        if cell === Cell()
            cells[i] = blank
        elseif cell.style.fg isa NoColor || cell.style.bg isa NoColor
            style = cell.style
            fg = style.fg isa NoColor ? base.fg : style.fg
            bg = style.bg isa NoColor ? base.bg : style.bg
            painted = Style(fg, bg, style.bold, style.dim, style.italic, style.underline, style.strikethrough, style.hyperlink)
            cells[i] = Cell(cell.char, painted, cell.suffix)
        end
    end
    cells
end
