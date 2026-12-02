import Markdown, Tachikoma

const CardKey = Tuple{Int,Symbol}
struct GroupKey
    firstcall::CardKey
end
const ActivityKey = Union{CardKey,GroupKey}
const ActivityClock = @NamedTuple{run::Symbol, started::UInt64, stopped::Union{Nothing,UInt64}}

struct TerminalCard
    key::CardKey
    call::ToolCall
    result::Union{ToolResult,Nothing}
end

userline(event::UserMessage) = terminaltext("❯ " * replace(eventtext(event), '\n' => "\n  "))

Base.@nospecializeinfer function terminalhistory(@nospecialize(history::Tuple))
    lines, styles = String[], Symbol[]
    cards = Dict{Int,TerminalCard}()
    groups = Dict{Int,Vector{Int}}()
    group = Int[]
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
                row = length(lines)
                isempty(group) && (groups[row] = group)
                push!(group, row)
                cards[row] = TerminalCard((index, call.id), call, nothing)
                pending[call.id] = row
            end
        elseif event isa ToolsCompleted
            for result in event.results
                row = pop!(pending, result.id, 0)
                iszero(row) && continue
                card = cards[row]
                cards[row] = TerminalCard(card.key, card.call, result)
            end
            isempty(event.results) || line("", :tool_gap)
        elseif event isa UserMessage
            group = Int[]
            empty!(pending)
            line(userline(event), :user)
            line("")
        elseif event isa FinalResponse
            group = Int[]
            empty!(pending)
            line(eventtext(event), :assistant)
            line("")
        elseif event isa Union{ContextChanged,ContextSummary}
            line("Earlier context compacted", :muted)
        else
            line("$(eventlabel(event)): $(eventtext(event))", :muted)
        end
    end
    (; lines, styles, cards, groups)
end

groupkey(snapshot, row) = GroupKey(snapshot.cards[row].key)

function activitycommit!(snapshot, commit, at_ns)
    any(event -> event isa ToolRequests, commit.events) || return snapshot
    before = length(commit.previous.history)
    for (row, calls) in snapshot.groups
        snapshot.cards[last(calls)].key[1] > before || continue
        get!(snapshot.clocks, groupkey(snapshot, row), (; commit.run, started=at_ns, stopped=nothing))
    end
    snapshot
end

function activityfinish!(snapshot, run, at_ns)
    for (key, clock) in snapshot.clocks
        clock.run === run && clock.stopped === nothing || continue
        snapshot.clocks[key] = merge(clock, (; stopped=at_ns))
    end
    snapshot
end

struct TerminalActivity{F}
    describe::F
    grouped::Bool
    jobs::Vector{Task}
    targets::Dict{Int,ActivityKey}
    markdown::Dict{Tuple{String,Int},Vector{Vector{Tachikoma.Span}}}
end

function activitygrouped(style)
    style in (:grouped, :flat) || throw(ArgumentError("Terminal activity must be :grouped or :flat."))
    style === :grouped
end

TerminalActivity(describe, style) = TerminalActivity(describe, activitygrouped(style), Task[], Dict{Int,ActivityKey}(), Dict{Tuple{String,Int},Vector{Vector{Tachikoma.Span}}}())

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
        if !isempty(snapshot.expanded)
            empty!(snapshot.expanded)
        else
            union!(snapshot.expanded, (card.key for card in values(snapshot.cards)))
            model.activity.grouped && union!(snapshot.expanded, (groupkey(snapshot, row) for row in keys(snapshot.groups)))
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

cardlabel(snapshot, card) = get(snapshot.labels, card.key, string(card.call.name))
cardtext(snapshot, card) = (card.result === nothing ? "· " : "• ") * cardlabel(snapshot, card)

function activitysuffix(snapshot, key, count, now)
    suffix = " $count $(count == 1 ? "call" : "calls")"
    clock = get(snapshot.clocks, key, nothing)
    clock === nothing && return suffix
    elapsed = max(clock.started, something(clock.stopped, now)) - clock.started
    seconds, tenths = divrem(elapsed ÷ 100_000_000, 10)
    "$suffix · $seconds.$(tenths)s"
end

function activitycaption(snapshot, rows, width, themed, now)
    key = groupkey(snapshot, first(rows))
    # Keep the latest available Fast label even if a newer label is still pending.
    latest = findlast(row -> haskey(snapshot.labels, snapshot.cards[row].key), rows)
    title = join(split(cardlabel(snapshot, snapshot.cards[latest === nothing ? last(rows) : rows[latest]])), ' ')
    suffix = activitysuffix(snapshot, key, length(rows), now)
    suffix = textwidth(suffix) < width ? suffix : ""
    room = width - textwidth(suffix)
    if textwidth(title) > room
        text = IOBuffer()
        used = 0
        for glyph in Base.Unicode.graphemes(title)
            used += textwidth(glyph)
            used >= room && break
            print(text, glyph)
        end
        title = String(take!(text)) * "…"
    end
    [Tachikoma.Span(title, jfstyle(:card, themed)), Tachikoma.Span(suffix, jfstyle(:muted, themed))]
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
