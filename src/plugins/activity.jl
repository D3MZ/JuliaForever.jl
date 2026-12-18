const CardKey = Tuple{Symbol,Int,Symbol}
struct GroupKey
    firstcall::CardKey
end
const ActivityKey = Union{CardKey,GroupKey}
const ActivityClock = @NamedTuple{run::Symbol, started::UInt64, stopped::Union{Nothing,UInt64}}

struct ToolCard
    key::CardKey
    call::ToolCall
    result::Union{ToolResult,Nothing}
end

userline(event) = sanitize("❯ " * replace(eventtext(event), '\n' => "\n  "))

function transcript(session)
    lines, styles = String[], Symbol[]
    cards = Dict{Int,ToolCard}()
    groups = Dict{Int,Vector{Int}}()
    rows = Dict{Int,UnitRange{Int}}()
    group = Int[]
    pending = Dict{Symbol,Int}()
    function line(text, style=:text)
        push!(lines, sanitize(text))
        push!(styles, style)
    end
    for (index, event) in enumerate(events(session))
        if event isa ToolRequests
            content = getfield(event, :content)
            isempty(content) || line(content, :assistant)
            calls = getfield(event, :calls)
            rows[index] = (length(lines) + 1):(length(lines) + length(calls))
            for i in 1:length(calls)
                call = getfield(calls, i)
                id = getfield(call, :id)
                line(string(getfield(call, :name)), :card)
                row = length(lines)
                isempty(group) && (groups[row] = group)
                push!(group, row)
                cards[row] = ToolCard((session.id, index, id), call, nothing)
                pending[id] = row
            end
        elseif event isa ToolsCompleted
            results = getfield(event, :results)
            for i in 1:length(results)
                result = getfield(results, i)
                id = getfield(result, :id)
                if haskey(pending, id)
                    row = pop!(pending, id)
                    card = cards[row]
                    cards[row] = ToolCard(card.key, card.call, result)
                end
            end
            isempty(results) || line("", :tool_gap)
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
    (; lines, styles, cards, groups, rows, assets=visualassets(session))
end

groupkey(snapshot, row) = GroupKey(snapshot.cards[row].key)

function activitycommit!(snapshot, commit, at_ns)
    before = length(visible(commit.previous).history)
    for (row, calls) in snapshot.groups
        snapshot.cards[last(calls)].key[2] > before && get!(snapshot.clocks, groupkey(snapshot, row), (; commit.run, started=at_ns, stopped=nothing))
    end
    snapshot
end

function activityfinish!(snapshot, run, at_ns)
    ticking(pair) = last(pair).run === run && isnothing(last(pair).stopped)
    for (key, clock) in Iterators.filter(ticking, snapshot.clocks)
        snapshot.clocks[key] = merge(clock, (; stopped=at_ns))
    end
    snapshot
end

activitygrouped(style) = (; grouped=true, flat=false)[style]

iscode(call::ToolCall) = call.name === :julia && call.arguments isa NamedTuple && get(call.arguments, :code, nothing) isa AbstractString
payload(card::ToolCard) = iscode(card.call) ? card.call.arguments.code : tooloutput(card.call.arguments)
@nospecializeinfer resulttext(@nospecialize(result::ToolResult)) = string(getfield(result, :id), " = ", tooloutput(getfield(result, :value)))

cardlabel(snapshot, card) = get(() -> string(getfield(card.call, :name)), snapshot.labels, card.key)
cardtext(snapshot, card) = (card.result === nothing ? "· " : "• ") * cardlabel(snapshot, card)

function grouplabel(snapshot, rows)
    latest = findlast(row -> haskey(snapshot.labels, snapshot.cards[row].key), rows)
    cardlabel(snapshot, snapshot.cards[isnothing(latest) ? last(rows) : rows[latest]])
end

callcount(rows) = "$(length(rows)) $(length(rows) == 1 ? "call" : "calls")"

activityparts(value...) = (" · ", value..., "s")

function activitytime(clock, now)
    elapsed = max(clock.started, something(clock.stopped, now)) - clock.started
    seconds, tenths = divrem(elapsed ÷ 100_000_000, 10)
    string(activityparts(seconds, '.', tenths)...)
end

function labelcard(view, (index, call, label))
    if any(row -> view.cards[row].call === call, get(view.rows, index, 1:0))
        labels = copy(view.labels)
        labels[(view.session, index, call.id)] = label
        merge(view, (; labels))
    else
        view
    end
end

queuelabels!(send, ::Nothing, slots, notice) = nothing
function queuelabels!(send, describe, slots, notice)
    commit = notice.value
    index = length(visible(commit.previous).history)
    for event in Iterators.filter(!ischatentry, commit.events)
        index += 1
        for call in eventcalls(event)
            task = Threads.@spawn let index = $index
                label = Base.acquire(() -> invokelatest(describe, call), slots)
                if label isa AbstractString && !isempty(label)
                    send(Notice(notice.session, notice.run, :tool_label, (index, call, String(label)), time_ns(), notice.chat))
                end
            end
            monitor!(repairsink(send), task)
            errormonitor(task)
        end
    end
end
