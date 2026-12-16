const ReplyCache = Dict{Tuple{String,Int,Theme},Vector{Vector{Span}}}

struct TerminalActivity{F}
    describe::F
    grouped::Bool
    jobs::TaskQueue
    labels::Base.Semaphore
    replies::ReplyCache
end

TerminalActivity(describe, style) = TerminalActivity(describe, activitygrouped(style), TaskQueue(capacity=typemax(Int)), Base.Semaphore(DEFAULTS.instructions.tool_label_concurrency), ReplyCache())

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

function tooltoggle!(model, key)
    viewport!(model.pointer, nothing)
    empty!(model.transcript)
    toggle!(model, key)
end

function toggle!(model, ::Nothing)
    ids = slots(model.views[model.selected])
    open = all(id -> isempty(model.views[id].expanded), ids)
    for id in ids
        snapshot = model.views[id]
        if open
            union!(snapshot.expanded, (card.key for card in values(snapshot.cards)))
            model.activity.grouped && union!(snapshot.expanded, (groupkey(snapshot, row) for row in keys(snapshot.groups)))
        else
            empty!(snapshot.expanded)
        end
    end
    model
end

function toggle!(model, key::ActivityKey)
    card = key isa GroupKey ? key.firstcall : key
    expanded = model.views[first(card)].expanded
    key in expanded ? delete!(expanded, key) : push!(expanded, key)
end

jfstyle(role) = tstyle(get((text=:text, user=:primary, card=:accent), role, :text_dim); bold=role === :card)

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
    ActivityButton(snapshot, groupkey(snapshot, first(rows)), grouplabel(snapshot, rows), width; suffix=" · $(callcount(rows))")
end

activityclock(views, key::GroupKey) = get(views[first(key.firstcall)].clocks, key, nothing)::Union{Nothing,ActivityClock}
activityclock(views, ::CardKey) = nothing

function carddetails(card, width)
    code = iscode(card.call)
    content = sanitize(first(payload(card), 12_000))
    muted = tstyle(:text_dim)
    lines = [[Span("  $(card.call.name)", muted)]]
    for part in split(content, '\n')
        line = "  " * part
        push!(lines, code ? codeparts(line, muted) : [Span(line, muted)])
    end
    if card.result !== nothing
        result = sanitize("  " * first(resulttext(card.result), 12_000))
        append!(lines, spanrows(result, muted))
    end
    wraprows(lines, width)
end
