import Tachikoma
import Tachikoma: Theme, ALL_THEMES, LIGHT_THEMES, DARK_THEMES, theme, to_rgb

themes(light) = light ? LIGHT_THEMES : DARK_THEMES
islight(theme) = theme in LIGHT_THEMES
themelabel(theme) = titlecase(replace(theme.name, '_' => ' '))
themegroup(light) = light ? "Light" : "Dark"

findtheme(value) = nothing
function findtheme(value::AbstractString)
    name = replace(lowercase(strip(value)), r"[\s-]+" => "_")
    index = findfirst(theme -> theme.name == name, ALL_THEMES)
    index === nothing ? nothing : ALL_THEMES[index]
end

palette(settings) = something(findtheme(get(settings, :theme, nothing)), first(ALL_THEMES))

themestatus(theme) = "Theme: $(themelabel(theme))"
function settheme!(host, theme)
    lock(host.state) do value
        status = setpreferences!(host, (; theme=theme.name), themestatus(theme))
        publishhost(host, Notice(value[].active, :appearance, :theme, theme))
        status
    end
end

themeoptions() = "Themes: " * join((theme.name for theme in ALL_THEMES), ", ")
function dispatchcommand(host, selected, ::Val{:themes}, argument)
    theme = findtheme(argument)
    theme === nothing ? themeoptions() : settheme!(host, theme)
end
