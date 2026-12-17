webtheme(interface) = something(interface.service(:theme), DEFAULT_THEME)
webscheme(theme) = lowercase(themegroup(islight(theme)))

function webcolor(color)
    rgb = to_rgb(color)
    "#" * join(lpad(string(value; base=16), 2, '0') for value in (rgb.r, rgb.g, rgb.b))
end

const WEBPALETTES = Dict(colors.name => NamedTuple{THEME_ROLES}(colors) for colors in (PALETTES.dark..., PALETTES.light...))
webcolor(theme, role) = haskey(WEBPALETTES, theme.name) ? WEBPALETTES[theme.name][role] : webcolor(getfield(theme, role))

function webstyle(io, selector, fields, rules...)
    print(io, selector, "{", rules...)
    for (name, value) in fields
        print(io, "--", replace(string(name), '_' => '-'), ":", value, ";")
    end
    println(io, "}")
end

function webthemesheet()
    sprint() do io
        webstyle(io, ":root", pairs(PALETTES.writing.system))
        for theme in ALL_THEMES
            colors = (role => webcolor(theme, role) for role in THEME_ROLES)
            webstyle(io, ":root[data-theme=\"$(theme.name)\"]", colors, "color-scheme:$(webscheme(theme));")
        end
        for theme in (PALETTES.dark..., PALETTES.light...)
            writing = merge(PALETTES.writing.bundled, theme.writing)
            webstyle(io, ":root[data-theme=\"$(theme.name)\"]", pairs(writing))
        end
        for (theme, colors) in pairs(PALETTES.workspace)
            webstyle(io, ":root[data-theme=\"$theme\"] .workspace", pairs(colors), "background:var(--bg);")
        end
    end
end

function webfavicon(theme)
    bg, fg = webcolor(theme, :bg), webcolor(theme, :title)
    svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><rect width="40" height="40" rx="10" fill="$bg"/><text x="7" y="28" font-family="monospace" font-size="25" fill="$fg">jf</text></svg>"""
    "data:image/svg+xml," * HTTP.escapeuri(svg)
end
