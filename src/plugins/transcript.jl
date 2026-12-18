noticeinitial(::Val{:started}, notice) = notice.value.initial
noticeinitial(::Val{:snapshot}, notice) = notice.value
noticeinitial(::Val, notice) = Session(notice.session)

function project!(views, source::Session, chat=source.id; status="")
    get!(views, source.id) do
        if source.id !== chat
            root = get!(() -> conversationview(Session(chat)), views, chat)
            push!(root.turns, source.id)
        end
        conversationview(source; chat, status)
    end
end

issettled(view) = isempty(view.pending) && isempty(view.turns)

function release!(views, view)
    filter!(!=(view.session), views[view.chat].turns)
    delete!(views, view.session)
end

headline(view) = (view.status, view.lastreply, isempty(view.pending))

function present!(views, previous, updated)
    views[updated.session] = updated
    if updated.session !== updated.chat && headline(previous) !== headline(updated)
        root = views[updated.chat]
        running = root.running + !isempty(updated.pending) - !isempty(previous.pending)
        lastreply = isempty(updated.lastreply) ? root.lastreply : updated.lastreply
        views[updated.chat] = merge(root, (; updated.status, lastreply, running))
    end
    previous, updated
end

function present!(views, notice::Notice, kind::Val=Val(notice.kind))
    current = get(() -> project!(views, noticeinitial(kind, notice), notice.chat), views, notice.session)
    active = notice.run === current.run || notice.kind === :tool_label ? current : merge(current, (; run=notice.run))
    present!(views, current, present(active, notice, kind))
end

function refreshview(snapshot, session, status; usage=snapshot.usage)
    source, previous = visible(session), snapshot.source
    state = merge(snapshot, (; status, usage, EMPTY_STREAM..., clocks=copy(snapshot.clocks)))
    if source === previous
        state
    else
        shared = length(source.history) >= length(previous.history) && (source.history.log === previous.history.log || all(i -> source.history[i] === previous.history[i], eachindex(previous.history)))
        merge(state, content(source), shared ? (;) : activity())
    end
end

function present(snapshot, ::Val{:started}, handle)
    outbox = handle.input isa UserMessage ? [snapshot.outbox; handle.id => userline(handle.input)] : snapshot.outbox
    status, compaction = isempty(snapshot.pending) ? ("Running", nothing) : (snapshot.status, snapshot.compaction)
    merge(snapshot, (; outbox, pending=[snapshot.pending; handle.id], status, compaction))
end

clearecho(snapshot, run) = merge(snapshot, (; outbox=filter(entry -> first(entry) !== run, snapshot.outbox)))

function present(snapshot, notice::Notice, ::Val{:commit})
    commit = notice.value
    usage = snapshot.usage isa AbstractString ? snapshot.usage : nothing
    next = refreshview(snapshot, restore(commit), "Running"; usage)
    activitycommit!(clearecho(next, commit.run), commit, notice.at_ns)
end

function present(snapshot, notice::Notice, ::Val{:finished})
    finish!(refreshview(snapshot, notice.value, something(snapshot.compaction, "Complete")), notice)
end
function present(snapshot, notice::Notice, ::Val{:failed})
    finish!(merge(snapshot, (; status=notice.value, EMPTY_STREAM..., clocks=copy(snapshot.clocks))), notice)
end
function finish!(snapshot, notice::Notice)
    pending = filter(!isequal(notice.run), snapshot.pending)
    status = isempty(pending) ? snapshot.status : "Running"
    next = merge(clearecho(snapshot, notice.run), (; pending, status, compaction=nothing))
    activityfinish!(next, notice.run, notice.at_ns)
end
present(snapshot, notice::Notice, kind::Val) = present(snapshot, kind, notice.value)
present(snapshot, ::Val{:snapshot}, session) = refreshview(snapshot, session, "Complete")
function present!(views, notice::Notice{StreamDelta}, ::Val{:delta})
    snapshot = get(() -> project!(views, Session(notice.session), notice.chat), views, notice.session)
    notice.value.kind === :text ? draft!(views, snapshot, notice) : (snapshot, snapshot)
end

function draft!(views, snapshot, notice)
    buffer = @something snapshot.buffer IOBuffer()
    write(buffer, sanitize(notice.value.text))
    # Fixed extent over the current Memory, not a live view of a growing vector.
    streaming = StringView(view(buffer.data, 1:position(buffer)))
    present!(views, snapshot, merge(snapshot, (; run=notice.run, buffer, streaming, status="Streaming")))
end

present(snapshot, ::Val{:compaction}, status) = merge(snapshot, (; status, compaction=status))
present(snapshot, ::Val{:tool_label}, value) = labelcard(snapshot, value)
present(snapshot, ::Val{:status}, status) = merge(snapshot, (; status=string(status)))
present(snapshot, ::Val{:account}, account) = merge(snapshot, (; account))
present(snapshot, ::Val{:usage}, usage) = merge(snapshot, (; usage))
present(snapshot, ::Val, value) = snapshot

function usagereport(history)
    totals = latest = EMPTYUSAGE
    cache_write = 0
    usd = context_tokens = model_id = nothing
    windows = Dict{String,Int}()
    for event in history
        if event isa Union{ToolRequests,FinalResponse}
            details = responseusage(event)
            latest = addusage(EMPTYUSAGE, event)
            totals = map(+, totals, latest)
            tokens = latest.input + latest.output
            cache_write += details.cache_write
            usd = addcost(usd, details.usd)
            model_id = details.model_id
            context_tokens = tokens > 0 ? tokens : nothing
            window = details.context_window
            if model_id isa AbstractString && window isa Integer && window > 0
                windows[model_id] = window
            end
        elseif event isa ContextSelection
            context_tokens = nothing
        end
    end
    (; totals, cache_write, usd, latest, context_tokens, model_id, windows)
end
