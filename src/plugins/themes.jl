import Tachikoma

themes(light::Bool) = light ? Tachikoma.LIGHT_THEMES : Tachikoma.DARK_THEMES
islight(theme::Tachikoma.Theme) = theme in Tachikoma.LIGHT_THEMES
themelabel(theme) = titlecase(replace(theme.name, '_' => ' '))
themegroup(light::Bool) = light ? "Light" : "Dark"

findtheme(value) = nothing
function findtheme(value::AbstractString)
    name = replace(lowercase(strip(value)), r"[\s-]+" => "_")
    index = findfirst(theme -> theme.name == name, Tachikoma.ALL_THEMES)
    index === nothing ? nothing : Tachikoma.ALL_THEMES[index]
end

palette(settings) = something(findtheme(get(settings, :theme, nothing)), first(Tachikoma.ALL_THEMES))

themestatus(theme) = "Theme: $(themelabel(theme))"
function settheme!(host::Host, theme::Tachikoma.Theme)
    lock(host.state) do value
        status = setpreferences!(host, (; theme=theme.name), themestatus(theme))
        publishhost(host, Notice(value[].active, :appearance, :theme, theme))
        status
    end
end

themeoptions() = "Themes: " * join((theme.name for theme in Tachikoma.ALL_THEMES), ", ")
function dispatchcommand(host::Host, selected, ::Val{:themes}, argument)
    theme = findtheme(argument)
    theme === nothing ? themeoptions() : settheme!(host, theme)
end
