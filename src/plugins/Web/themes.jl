webtheme(interface) = something(interface.service(:theme), first(Tachikoma.ALL_THEMES))
webscheme(theme) = lowercase(themegroup(islight(theme)))

function webcolor(color)
    rgb = Tachikoma.to_rgb(color)
    "#" * join(lpad(string(value; base=16), 2, '0') for value in (rgb.r, rgb.g, rgb.b))
end

function webthemesheet()
    sprint() do io
        for theme in Tachikoma.ALL_THEMES
            print(io, ":root[data-theme=\"", theme.name, "\"]{color-scheme:", webscheme(theme), ";")
            for role in fieldnames(Tachikoma.Theme)
                role === :name && continue
                print(io, "--", replace(string(role), '_' => '-'), ":", webcolor(getfield(theme, role)), ";")
            end
            println(io, "}")
        end
    end
end

function webfavicon(theme)
    bg, fg = webcolor(theme.bg), webcolor(theme.title)
    svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><rect width="40" height="40" rx="10" fill="$bg"/><text x="7" y="28" font-family="monospace" font-size="25" fill="$fg">jf</text></svg>"""
    "data:image/svg+xml," * HTTP.escapeuri(svg)
end
