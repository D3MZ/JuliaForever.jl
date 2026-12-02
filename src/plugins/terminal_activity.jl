import Markdown, Tachikoma

struct TerminalCard
    key::Tuple{Int,Symbol}
    call::ToolCall
    result::Union{ToolResult,Nothing}
end

userline(event::UserMessage) = terminaltext("❯ " * replace(eventtext(event), '\n' => "\n  "))

Base.@nospecializeinfer function terminalhistory(@nospecialize(history::Tuple))
    lines, styles = String[], Symbol[]
    cards = Dict{Int,TerminalCard}()
    pending = Dict{Symbol,Int}()
    function line(text, style=:text)
        push!(lines, terminaltext(text))
        push!(styles, style)
    end
    for (index, event) in enumerate(history)
        if event isa ToolRequests
            isempty(event.content) || line(event.content, :assistant)
            for call in event.calls
                line(string(call.name), :card)
                cards[length(lines)] = TerminalCard((index, call.id), call, nothing)
                pending[call.id] = length(lines)
            end
        elseif event isa ToolsCompleted
            for result in event.results
                row = pop!(pending, result.id, 0)
                iszero(row) && continue
                card = cards[row]
                cards[row] = TerminalCard(card.key, card.call, result)
            end
            isempty(event.results) || line("")
        elseif event isa UserMessage
            line(userline(event), :user)
            line("")
        elseif event isa FinalResponse
            line(eventtext(event), :assistant)
            line("")
        elseif event isa Union{ContextChanged,ContextSummary}
            line("Earlier context compacted", :muted)
        else
            line("$(eventlabel(event)): $(eventtext(event))", :muted)
        end
    end
    (; lines, styles, cards)
end

const CardKey = Tuple{Int,Symbol}
struct TerminalActivity{F}
    describe::F
    jobs::Vector{Task}
    targets::Dict{Int,CardKey}
    markdown::Dict{Tuple{String,Int},Vector{Vector{Tachikoma.Span}}}
end
TerminalActivity(describe) = TerminalActivity(describe, Task[], Dict{Int,CardKey}(), Dict{Tuple{String,Int},Vector{Vector{Tachikoma.Span}}}())

function replyrows(activity, text, width, themed)
    rail = Tachikoma.Span("│ ", jfstyle(:muted, themed))
    width <= 2 && return [[rail]]
    if occursin(r"\*|`|^\s*[#>]|\n\s*[-+]|\[.+\]\("m, text)
        cache = activity.markdown
        key = (text, width)
        length(cache) >= 64 && !haskey(cache, key) && empty!(cache)
        rows = get!(cache, key) do
            rendered = sprint(Markdown.term, Markdown.parse(text), width - 2; context=:color => true)
            lines = [Tachikoma.parse_ansi(line) for line in split(rendered, '\n')]
            Tachikoma._wrap_content(lines, width - 2)
        end
        return [[rail; row] for row in rows]
    end
    [[rail, Tachikoma.Span(row, jfstyle(:text, themed))] for row in Tachikoma._wrap_content(String.(split(text, '\n')), width - 2)]
end

function codeparts(line, style)
    chars = collect(line)
    spans = Tachikoma.Span[]
    offset = 1
    for token in Tachikoma.tokenize_code("julia", chars)
        offset < token.start && push!(spans, Tachikoma.Span(String(chars[offset:(token.start - 1)]), style))
        push!(spans, Tachikoma.Span(String(chars[token.start:token.stop]), Tachikoma.token_style(token.kind)))
        offset = token.stop + 1
    end
    offset <= length(chars) && push!(spans, Tachikoma.Span(String(chars[offset:end]), style))
    spans
end

function queuelabels!(model, notice, snapshot)
    activity = model.activity
    activity.describe === nothing && return
    filter!(!istaskdone, activity.jobs)
    next = length(notice.value.previous.history)
    for row in sort!(collect(keys(snapshot.cards)))
        card = snapshot.cards[row]
        card.key[1] > next || continue
        length(activity.jobs) < 4 || break
        task = Threads.@spawn begin
            label = try
                Base.invokelatest(activity.describe, card.call)
            catch error
                error isa InterruptException && rethrow()
                nothing
            end
            if label !== nothing && model.display.open[]
                queue!(model, Notice(notice.session, notice.run, :tool_label, (card, label)))
            end
        end
        push!(activity.jobs, task)
    end
end

function labelcard!(snapshot, (described, label))
    for card in values(get(snapshot, :cards, (;)))
        card.key == described.key && card.call === described.call || continue
        snapshot.labels[card.key] = String(label)
        break
    end
    snapshot
end

function tooltoggle!(model, key)
    snapshot = model.views[model.selected]
    if key === nothing
        keys = (card.key for card in values(snapshot.cards))
        if !isempty(snapshot.expanded)
            empty!(snapshot.expanded)
        else
            union!(snapshot.expanded, keys)
        end
    elseif key in snapshot.expanded
        delete!(snapshot.expanded, key)
    else
        push!(snapshot.expanded, key)
    end
end

function transcriptclick!(model, event)
    model.hotkeys === nothing && event.button === Tachikoma.mouse_left && event.action === Tachikoma.mouse_press || return false
    pane = transcriptpane(model)
    contains(pane.last_area, event.x, event.y) || return false
    key = get(model.activity.targets, pane.offset + event.y - pane.last_area.y + 1, nothing)
    key === nothing && return false
    tooltoggle!(model, key)
    true
end

# The default palette mirrors JF3; an agent-supplied theme overrides it.
function jfstyle(style, themed)
    style === :text && return Tachikoma.tstyle(:text)
    if themed
        field = style === :user ? :primary : style === :card ? :accent : :text_dim
        return Tachikoma.tstyle(field; bold=style === :card)
    end
    color = style === :user ? Tachikoma.ColorRGB(153, 138, 239) :
            style === :card ? Tachikoma.ColorRGB(118, 176, 158) : Tachikoma.Color256(245)
    Tachikoma.Style(; fg=color, bold=style === :card)
end

function cardtext(snapshot, card)
    title = get(snapshot.labels, card.key, string(card.call.name))
    (card.result === nothing ? "· " : "• ") * title
end

function carddetails(card, width, themed)
    args = card.call.arguments
    code = card.call.name === :julia && args isa NamedTuple && get(args, :code, nothing) isa AbstractString
    payload = terminaltext(firstchars(code ? args.code : tooloutput(args), 12_000))
    muted = jfstyle(:muted, themed)
    lines = [[Tachikoma.Span("  $(card.call.name)", muted)]]
    for part in split(payload, '\n')
        line = "  " * part
        push!(lines, code ? codeparts(line, muted) : [Tachikoma.Span(line, muted)])
    end
    if card.result !== nothing
        result = terminaltext("  $(card.result.id) = $(firstchars(tooloutput(card.result.value), 12_000))")
        append!(lines, [[Tachikoma.Span(part, muted)] for part in split(result, '\n')])
    end
    Tachikoma._wrap_content(lines, width)
end
