import Tachikoma
import Tachikoma: Theme, Color256, theme, to_rgb

const THEME_ROLES = Base.tail(fieldnames(Theme))
const PALETTES = let path = joinpath(@__DIR__, "themes.toml")
    include_dependency(path)
    loadsettings(path)
end

# Tachikoma uses indexed colors. Match the fixed xterm cube and grayscale,
# leaving the first 16 (terminal-configurable) colors out of the search.
function indexed(hex)
    r, g, b = map(i -> parse(Int, hex[i:i+1]; base=16), (2, 4, 6))
    Color256(argmin(16:255) do code
        rgb = to_rgb(Color256(code))
        abs2(r - rgb.r) + abs2(g - rgb.g) + abs2(b - rgb.b)
    end)
end

palette256(colors) = Theme(colors.name, map(role -> indexed(colors[role]), THEME_ROLES)...)
const DARK_THEMES = (map(palette256, PALETTES.dark)..., Tachikoma.DARK_THEMES...)
const LIGHT_THEMES = (map(palette256, PALETTES.light)..., Tachikoma.LIGHT_THEMES...)
const ALL_THEMES = (DARK_THEMES..., LIGHT_THEMES...)

themes(light) = light ? LIGHT_THEMES : DARK_THEMES
islight(theme) = theme in LIGHT_THEMES
themelabel(theme) = titlecase(replace(theme.name, '_' => ' '))
themegroup(light) = light ? "Light" : "Dark"

function findtheme(value::AbstractString)
    name = replace(lowercase(strip(value)), r"[\s-]+" => "_")
    only(theme for theme in ALL_THEMES if theme.name == name)
end

const DEFAULT_THEME = findtheme(DEFAULTS.theme)
palette(settings) = findtheme(get(settings, :theme, DEFAULTS.theme))

themestatus(theme) = "Theme: $(themelabel(theme))"
function settheme!(host, theme)
    lock(host.state) do value
        status = setpreferences!(host, (; theme=theme.name), themestatus(theme))
        publishhost!(host, Notice(value[].active, :appearance, :theme, theme))
        status
    end
end

themeoptions() = "Themes: " * join((theme.name for theme in ALL_THEMES), ", ")
function dispatchcommand(host, selected, ::Val{:themes}, argument)
    isempty(argument) ? themeoptions() : settheme!(host, findtheme(argument))
end
