isweburl(url) = !isempty(url) && occursin(r"\Ahttps?://[^/?#]"i, url) && all(c -> isprint(c) && !isspace(c) && c != '\\', url)
# Local files use terminal-managed hyperlinks, never the app's opener.
isfileurl(url) = occursin(r"\Afile:///(?!/)(?:[a-z0-9._~!$&'()*+,;=:@/-]|%(?!00|2f|5c)[0-9a-f]{2})+\z"i, url)

function markdownspans(line)
    spans = Tachikoma.Span[]
    theme = Tachikoma.theme()
    for (text, annotations) in Base.eachregion(line)
        index = findfirst(a -> a.label === :link, annotations)
        url = index === nothing ? "" : string(annotations[index].value)
        link = isweburl(url) || isfileurl(url) ? url : ""
        faces = [(; region=1:ncodeunits(text), a.label, a.value) for a in annotations if a.label === :face]
        part = Base.AnnotatedString(String(text), faces)
        for span in Tachikoma.parse_ansi(sprint(print, part; context=:color => true))
            style = span.style
            fg = isempty(link) ? (style.fg isa Tachikoma.NoColor ? theme.text : theme.text_bright) : theme.primary
            push!(spans, Tachikoma.Span(span.content, restyle(style; fg, bg=Tachikoma.NoColor(), underline=style.underline || !isempty(link), hyperlink=link)))
        end
    end
    spans
end

function markdownrows(text, width)
    buffer = Base.AnnotatedIOBuffer()
    Markdown.term(buffer, Markdown.parse(text), width)
    rendered = read(seekstart(buffer), Base.AnnotatedString)
    wraprows(markdownspans.(split(rendered, '\n')), width)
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
    else
        run(pipeline(ignorestatus(`$opener $url`); stdin=devnull, stdout=devnull, stderr=devnull); wait=false)
    end
    nothing
end
