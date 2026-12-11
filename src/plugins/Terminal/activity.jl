
const CardKey = Tuple{Symbol,Int,Symbol}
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

userline(event) = sanitize("❯ " * replace(eventtext(event), '\n' => "\n  "))

function terminalhistory(session)
    history = session.history
    lines, styles = String[], Symbol[]
    cards = Dict{Int,TerminalCard}()
    groups = Dict{Int,Vector{Int}}()
    group = Int[]
    pending = Dict{Symbol,Int}()
    function line(text, style=:text)
        push!(lines, sanitize(text))
        push!(styles, style)
    end
    for index in 1:length(history)
        event = history[index]
        if event isa ToolRequests
            isempty(event.content) || line(event.content, :assistant)
            for call in event.calls
                line(string(call.name), :card)
                row = length(lines)
                isempty(group) && (groups[row] = group)
                push!(group, row)
                cards[row] = TerminalCard((session.id, index, call.id), call, nothing)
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
        elseif event isa ContextSelection
            line("Earlier context compacted", :muted)
        else
            group = Int[]
            line(join(eventparts(event), ": "), :muted)
        end
    end
    (; lines, styles, cards, groups, assets=collect(Asset, visualassets(session)))
end

groupkey(snapshot, row) = GroupKey(snapshot.cards[row].key)

function activitycommit!(snapshot, commit, at_ns)
    before = length(commit.previous.history)
    for (row, calls) in snapshot.groups
        snapshot.cards[last(calls)].key[2] > before && get!(snapshot.clocks, groupkey(snapshot, row), (; commit.run, started=at_ns, stopped=nothing))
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

const ReplyCache = Dict{Tuple{String,Int,Theme},Vector{Vector{Span}}}

struct TerminalActivity{F}
    describe::F
    grouped::Bool
    jobs::TaskQueue
    replies::ReplyCache
end

function activitygrouped(style)
    style in (:grouped, :flat) || throw(ArgumentError("Terminal activity must be :grouped or :flat."))
    style === :grouped
end

TerminalActivity(describe, style) = TerminalActivity(describe, activitygrouped(style), TaskQueue(capacity=typemax(Int)), ReplyCache())

spanrows(text, style) = [[Span(row, style)] for row in split(text, '\n')]

wraprows(rows, width) = Tachikoma._wrap_content(rows, width)
wraprows(text, width, style) = wraprows(spanrows(text, style), width)

function replyrows(activity::TerminalActivity, text, width)
    cache = activity.replies
    get!(cache, (text, width, theme())) do
        length(cache) >= 64 && pop!(cache)
        prefix = Span("│ ", tstyle(:text_dim))
        [[prefix; row] for row in replyrows(text, width - 2, tstyle(:text))]
    end
end

function replyrows(text, width, style)
    if width <= 0
        [Span[]]
    elseif occursin(r"\*|`|^\s*[#>]|\n\s*[-+]|\[.+\]\(|<https?://"im, text)
        markdownrows(text, width)
    else
        wraprows(text, width, style)
    end
end

function codeparts(line, style)
    chars = collect(line)
    spans = Span[]
    offset = 1
    for token in tokenize_code("julia", chars)
        offset < token.start && push!(spans, Span(String(chars[offset:(token.start - 1)]), style))
        push!(spans, Span(String(chars[token.start:token.stop]), token_style(token.kind)))
        offset = token.stop + 1
    end
    offset <= length(chars) && push!(spans, Span(String(chars[offset:end]), style))
    spans
end

queuelabels!(activity::TerminalActivity{Nothing}, notice, snapshot) = activity
function queuelabels!(activity::TerminalActivity, notice, snapshot)
    available = max(0, 4 - activity.jobs.active[])
    next = length(notice.value.previous.history)
    rows = sort!([row for (row, card) in snapshot.cards if card.key[2] > next])
    for row in Iterators.take(rows, available)
        card = snapshot.cards[row]
        spawn_task!(activity.jobs, :tool_label) do
            label = invokelatest(activity.describe, card.call)
            Notice(notice.session, notice.run, :tool_label, (card, label))
        end
    end
    activity
end

function labelcard!(snapshot, (described, label))
    for card in values(snapshot.cards)
        label isa AbstractString && !isempty(label) && card.key == described.key && card.call === described.call || continue
        snapshot.labels[card.key] = String(label)
        break
    end
    snapshot
end

function tooltoggle!(model, key)
    viewport!(model.pointer, nothing)
    empty!(model.transcript)
    toggle!(model, key)
end

function toggle!(model, ::Nothing)
    slots = terminalslots(model.chat, model.selected)
    open = !any(id -> !isempty(model.views[id].expanded), slots)
    for id in slots
        snapshot = model.views[id]
        empty!(snapshot.expanded)
        open && union!(snapshot.expanded, (card.key for card in values(snapshot.cards)))
        open && model.activity.grouped && union!(snapshot.expanded, (groupkey(snapshot, row) for row in keys(snapshot.groups)))
    end
    model
end

function toggle!(model, key::ActivityKey)
    card = key isa GroupKey ? key.firstcall : key
    expanded = model.views[first(card)].expanded
    key in expanded ? delete!(expanded, key) : push!(expanded, key)
end

jfstyle(role) = tstyle(get((text=:text, user=:primary, card=:accent), role, :text_dim); bold=role === :card)

cardlabel(snapshot, card) = get(() -> string(card.call.name), snapshot.labels, card.key)
cardtext(snapshot, card) = (card.result === nothing ? "· " : "• ") * cardlabel(snapshot, card)

struct ActivityButton
    key::ActivityKey
    widget::Button{PlainButton}
    inset::Int
    width::Int
end

function ActivityButton(snapshot, key::ActivityKey, title, width; inset=0, suffix="")
    marker = key in snapshot.expanded ? "▾ " : "▸ "
    room = width - inset - textwidth(marker)
    style = jfstyle(:card)
    detail = textwidth(suffix) < room ? suffix : ""
    title = join(split(sanitize(title)), ' ')
    label = truncate_to_width(marker * truncate_to_width(title, room - textwidth(detail)) * detail, width - inset)

    cells = textwidth(label)
    padded = label * (" " ^ max(0, cells - length(label)))
    widget = Button(padded; button_style=ButtonStyle(; decoration=PlainButton(), normal=style, focused=style))
    ActivityButton(key, widget, inset, cells)
end

function ActivityButton(snapshot, rows, width)
    key = groupkey(snapshot, first(rows))

    latest = findlast(row -> haskey(snapshot.labels, snapshot.cards[row].key), rows)
    title = cardlabel(snapshot, snapshot.cards[latest === nothing ? last(rows) : rows[latest]])
    count = length(rows)
    suffix = " · $count $(count == 1 ? "call" : "calls")"
    ActivityButton(snapshot, key, title, width; suffix)
end

function activitytime(clock, now)
    elapsed = max(clock.started, something(clock.stopped, now)) - clock.started
    seconds, tenths = divrem(elapsed ÷ 100_000_000, 10)
    " · $seconds.$(tenths)s"
end

activityclock(views, key::GroupKey) = get(views[first(key.firstcall)].clocks, key, nothing)::Union{Nothing,ActivityClock}
activityclock(views, ::CardKey) = nothing

function carddetails(card, width)
    args = card.call.arguments
    code = card.call.name === :julia && args isa NamedTuple && get(args, :code, nothing) isa AbstractString
    payload = sanitize(first(code ? args.code : tooloutput(args), 12_000))
    muted = tstyle(:text_dim)
    lines = [[Span("  $(card.call.name)", muted)]]
    for part in split(payload, '\n')
        line = "  " * part
        push!(lines, code ? codeparts(line, muted) : [Span(line, muted)])
    end
    if card.result !== nothing
        result = sanitize("  $(card.result.id) = $(first(tooloutput(card.result.value), 12_000))")
        append!(lines, spanrows(result, muted))
    end
    wraprows(lines, width)
end
