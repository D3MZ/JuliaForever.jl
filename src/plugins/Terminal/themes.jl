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
preview(picker::ThemePicker, theme) = themes(picker.light)[Tachikoma.value(picker.list)]

terminaltheme(callback) = Tachikoma.theme()
terminaltheme(callback::Base.Fix1{typeof(submit),H}) where {H<:Host} = palette(hoststate(callback.x).agent.settings)
savetheme(callback, theme) = themestatus(theme)
savetheme(callback::Base.Fix1{typeof(submit),H}, theme) where {H<:Host} = settheme!(callback.x, theme)

function selecttheme!(model, theme)
    model.theme = theme
    for decoration in values(model.display.sessions)
        decoration.theme = nothing
    end
    nothing
end

function themepicker!(model, picker)
    reset!(model.pointer)
    model.themepicker = picker
    model.input.focused = picker === nothing
    nothing
end

function themecommand!(model, argument)
    if isempty(argument)
        decoration = get(model.display.sessions, model.selected, nothing)
        themepicker!(model, ThemePicker(something(displaytheme(decoration), model.theme)))
    else
        choosetheme!(model, findtheme(argument))
    end
    nothing
end

choosetheme!(model, ::Nothing) = (attach!(model, "Unknown theme. Run /themes to choose."); nothing)
function choosetheme!(model, theme::Tachikoma.Theme)
    selecttheme!(model, theme)
    attach!(model, savetheme(model.submit, theme))
    themepicker!(model, nothing)
end

function themekey!(model, picker, key, event)
    Tachikoma.handle_key!(picker.list, event)
    nothing
end
themekey!(model, picker, ::Val{:escape}, event) = themepicker!(model, nothing)
themekey!(model, picker, ::Val{:enter}, event) = choosetheme!(model, preview(picker, model.theme))
themekey!(model, picker, ::Val{:tab}, event) = themepicker!(model, ThemePicker(first(themes(!picker.light))))
themekey!(model, picker, ::Val{:backtab}, event) = themekey!(model, picker, Val(:tab), event)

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
    nothing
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
    nothing
end
