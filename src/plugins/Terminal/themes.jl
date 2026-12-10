struct ThemePicker
    list::Tachikoma.SelectableList
    light::Bool
end

function ThemePicker(theme::Tachikoma.Theme)
    light = islight(theme)
    pack = themes(light)
    selected = something(findfirst(==(theme), pack), 1)
    items = [Tachikoma.ListItem(themelabel(choice), Tachikoma.RESET) for choice in pack]
    ThemePicker(Tachikoma.SelectableList(items; selected, focused=true), light)
end

preview(::Nothing, theme) = theme
preview(picker::ThemePicker, _) = preview(picker)
preview(picker::ThemePicker) = themes(picker.light)[Tachikoma.value(picker.list)]

pick(theme::Tachikoma.Theme, name) = isempty(name) ? ThemePicker(theme) : something(findtheme(name), "Unknown theme. Run /themes to choose.")
pick(picker::ThemePicker, ::Val{:enter}) = preview(picker)
pick(picker::ThemePicker, ::Union{Val{:tab},Val{:backtab}}) = ThemePicker(first(themes(!picker.light)))

terminaltheme(callback) = Tachikoma.theme()
terminaltheme(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = palette(hoststate(callback.x).agent.settings)
savetheme(callback, theme) = themestatus(theme)
savetheme(callback::Base.Fix1{typeof(submit),H}, theme) where {H<:Host} = settheme!(callback.x, theme)

function selecttheme!(model, theme)
    model.theme = theme
    for decoration in values(model.display.sessions)
        decoration.theme = nothing
    end
end

function picker!(model, picker)
    reset!(model.pointer)
    model.input.focused = picker === nothing
    model.picker = picker
    focusweb!(model, model.web, false)
end

applytheme!(model, picker::ThemePicker) = picker!(model, picker)
applytheme!(model, status::AbstractString) = attach!(model, status)
function applytheme!(model, theme::Tachikoma.Theme)
    selecttheme!(model, theme)
    attach!(model, savetheme(model.submit, theme))
    picker!(model, nothing)
end

function drawthemes!(picker::ThemePicker, area, buffer)
    other = themegroup(!picker.light)
    hint = "↑↓ Preview · Tab $other · Enter Apply · Esc"
    box = Tachikoma.center(area, min(area.width, textwidth(hint) + 4), min(area.height, length(picker.list.items) + 3))
    title = Tachikoma.truncate_to_width("Themes · $(themegroup(picker.light))", box.width - 4; ellipsis="")
    inner = Tachikoma.render(Tachikoma.Block(; title), box, buffer)
    rows = Tachikoma.margin(inner; left=1, right=1, bottom=1)
    picker.list.highlight_style = Tachikoma.tstyle(:primary; bold=true)
    Tachikoma.render(picker.list, rows, buffer)
    footer = Tachikoma.anchor(inner, inner.width, min(1, inner.height); v=:bottom)
    Tachikoma.set_string!(buffer, footer.x + 1, footer.y, Tachikoma.truncate_to_width(hint, footer.width - 2; ellipsis=""), Tachikoma.tstyle(:text_dim), footer)
    nothing
end

function withtheme(draw, theme)
    previous, light = Tachikoma.theme(), Tachikoma.light_mode()
    try
        Tachikoma.set_theme!(theme)
        Tachikoma.set_light_mode!(islight(theme))
        draw()
    finally
        Tachikoma.set_theme!(previous)
        Tachikoma.set_light_mode!(light)
    end
end

# Tachikoma uses reset cells to distinguish visible raster regions from occluded ones.
function backdrop!(frame::Tachikoma.Frame, theme)
    (; buffer, gfx_regions) = frame
    visible = Tachikoma._filter_visible_gfx(gfx_regions, buffer)
    backdrop!(buffer.content, Tachikoma.Style(; fg=theme.text, bg=theme.bg))
    for region in visible, row in region.row:(region.row + region.height - 1), col in region.col:(region.col + region.width - 1)
        Tachikoma.set!(buffer, col, row, Tachikoma.Cell())
    end
end
Base.@noinline function backdrop!(cells::Vector{Tachikoma.Cell}, base::Tachikoma.Style)
    blank = Tachikoma.Cell(' ', base)
    @inbounds for i in eachindex(cells)
        cell = cells[i]
        if cell === Tachikoma.Cell()
            cells[i] = blank
        elseif cell.style.fg isa Tachikoma.NoColor || cell.style.bg isa Tachikoma.NoColor
            style = cell.style
            fg = style.fg isa Tachikoma.NoColor ? base.fg : style.fg
            bg = style.bg isa Tachikoma.NoColor ? base.bg : style.bg
            painted = Tachikoma.Style(fg, bg, style.bold, style.dim, style.italic, style.underline, style.strikethrough, style.hyperlink)
            cells[i] = Tachikoma.Cell(cell.char, painted, cell.suffix)
        end
    end
end
