import Markdown.StyledStrings: getface

isweburl(url) = occursin(r"\Ahttps?://[^/?#]"i, url) && all(c -> isprint(c) && !isspace(c) && c != '\\', url)

# Terminal-only file links require a hostless path with no encoded NUL or path separators.
isfileurl(url) = occursin(r"\Afile:///(?!/)(?:[a-z0-9._~!$&'()*+,;=:@/-]|%[0-9a-f]{2})+\z"i, url) &&
    !occursin(r"%(?:00|2f|5c)"i, url)

function markdownspan((text, annotations), theme)
    index = findfirst(a -> a.label === :link, annotations)
    url = index === nothing ? "" : string(annotations[index].value)
    linked = isweburl(url) || isfileurl(url)
    face = getface(annotations)
    fg = face.foreground == getface().foreground ? theme.text : theme.text_bright
    style = Tachikoma.Style(; fg=linked ? theme.primary : fg, hyperlink=linked ? url : "",
        bold=face.weight in (:medium, :semibold, :bold, :extrabold, :black), dim=face.weight in (:semilight, :light, :extralight, :thin),
        italic=face.slant in (:italic, :oblique), underline=linked || face.underline ∉ (false, nothing), strikethrough=face.strikethrough === true)
    Tachikoma.Span(text, style)
end

function markdownrows(text, width)
    buffer = Base.AnnotatedIOBuffer()
    Markdown.term(buffer, Markdown.parse(text), width)
    rendered = read(seekstart(buffer), Base.AnnotatedString)
    theme = Tachikoma.theme()
    rows = [[markdownspan(region, theme) for region in Base.eachregion(line)] for line in split(rendered, '\n')]
    wraprows(rows, width)
end

link(::Nothing, event) = nothing
function link(terminal::Tachikoma.Terminal, event)
    buffer = Tachikoma.previous_buf(terminal)
    url = buffer.content[Tachikoma.buf_index(buffer, event.x, event.y)].style.hyperlink
    isweburl(url) ? url : nothing
end

function activate!(model, url::String)
    opener = something(Sys.which("xdg-open"), Sys.which("open"), "")
    if isempty(opener)
        attach!(model, "Open the link with your terminal's link shortcut.")
        nothing
    else
        run(pipeline(ignorestatus(`$opener $url`); stdin=devnull, stdout=devnull, stderr=devnull); wait=false)
    end
end
