import Markdown
import Markdown.StyledStrings: getface

isweburl(url) = occursin(r"\Ahttps?://[^/?#]"i, url) && all(c -> isprint(c) && !isspace(c) && c != '\\', url)

isfileurl(url) = occursin(r"\Afile:///(?!/)(?:[a-z0-9._~!$&'()*+,;=:@/-]|%[0-9a-f]{2})+\z"i, url) &&
    !occursin(r"%(?:00|2f|5c)"i, url)

islinkurl(::Nothing) = false
islinkurl(url) = isweburl(url) || isfileurl(url)

function markdownspan((text, annotations), theme)
    index = findfirst(a -> a.label === :link, annotations)
    url = index === nothing ? nothing : string(annotations[index].value)
    face = getface(annotations)
    fg, hyperlink, underline = if islinkurl(url)
        theme.primary, url, true
    else
        color = face.foreground == getface().foreground ? theme.text : theme.text_bright
        color, "", face.underline ∉ (false, nothing)
    end
    style = Style(; fg, hyperlink, underline,
        bold=face.weight in (:medium, :semibold, :bold, :extrabold, :black), dim=face.weight in (:semilight, :light, :extralight, :thin),
        italic=face.slant in (:italic, :oblique), strikethrough=face.strikethrough === true)
    Span(text, style)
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
    buffer = previous_buf(terminal)
    url = buffer.content[buf_index(buffer, event.x, event.y)].style.hyperlink
    isweburl(url) ? url : nothing
end

function activate!(model, url::String)
    opener = something(Sys.which("xdg-open"), Sys.which("open"), "")
    if isempty(opener)
        attach!(model, "Open the link with your terminal's link shortcut.")
        model
    else
        run(pipeline(ignorestatus(`$opener $url`); stdin=devnull, stdout=devnull, stderr=devnull); wait=false)
    end
end
