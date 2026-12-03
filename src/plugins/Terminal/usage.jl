using Printf: @sprintf

function terminalresponseusage(event)
    native = event.native
    native isa NamedTuple || return (; cache_write=0, usd=nothing, model_id=nothing, context_window=nothing)
    if get(native, :protocol, nothing) === :chatgpt
        block = first(native.blocks)
        reported = get(block, :usage, (;))
        return (; cache_write=get(reported, :cacheWrite, 0), usd=get(get(reported, :cost, (;)), :total, nothing),
            model_id=get(native, :model_id, get(block, :model, nothing)), context_window=get(native, :context_window, nothing))
    end
    (; cache_write=get(native, :cache_write, 0), usd=get(native, :usd, nothing), model_id=get(native, :model_id, nothing), context_window=get(native, :context_window, nothing))
end

# Keep session totals across compaction, but don't use pre-compaction usage to
# estimate the size of the new context. The next reply provides a fresh count.
Base.@nospecializeinfer function terminalreport(@nospecialize(history::Tuple))
    input = output = cached = cache_write = 0
    usd = latest = context_tokens = model_id = nothing
    windows = Dict{String,Int}()
    for event in history
        if event isa Union{ToolRequests,FinalResponse}
            details = terminalresponseusage(event)
            latest = event.usage
            prompt, reply, read = get(latest, :input, 0), get(latest, :output, 0), get(latest, :cached, 0)
            input += prompt
            output += reply
            cached += read
            cache_write += details.cache_write
            details.usd isa Real && (usd = something(usd, 0.0) + details.usd)
            model_id = details.model_id
            context_tokens = prompt + reply > 0 ? prompt + reply : nothing
            window = details.context_window
            if model_id isa AbstractString && window isa Integer && window > 0
                windows[model_id] = window
            end
        elseif event isa Union{ContextChanged,ContextSummary}
            context_tokens = nothing
        end
    end
    (; totals=(; input, output, cached), cache_write, usd, latest, context_tokens, model_id, windows)
end

function formattokens(n)
    n < 1_000 && return string(n)
    n < 10_000 && return @sprintf("%.1fk", n / 1_000)
    n < 1_000_000 && return "$(round(Int, n / 1_000, RoundNearestTiesUp))k"
    n < 10_000_000 && return @sprintf("%.1fM", n / 1_000_000)
    "$(round(Int, n / 1_000_000, RoundNearestTiesUp))M"
end

function terminalstats(snapshot, settings)
    snapshot.usage isa AbstractString && return snapshot.usage
    report = snapshot.report
    totals = something(snapshot.usage, report.totals)
    model = settings === nothing ? nothing : settings.model
    subscribed = model !== nothing && subscription(model)
    model_id = model === nothing ? report.model_id : responsemodel(Val(model.protocol), model.model)
    parts = String[]
    uncached = totals.input - totals.cached - report.cache_write
    for (prefix, n) in (("↑", uncached), ("↓", totals.output), ("R", totals.cached), ("W", report.cache_write))
        n > 0 && push!(parts, prefix * formattokens(n))
    end
    latest = report.latest
    if latest !== nothing && totals.cached + report.cache_write > 0
        prompt = get(latest, :input, 0)
        prompt > 0 && push!(parts, @sprintf("CH%.1f%%", 100 * get(latest, :cached, 0) / prompt))
    end
    estimate = get(totals, :cost, nothing)
    if snapshot.usage === nothing && settings !== nothing
        estimate = cost(settings.prices, totals)
    end
    estimate === nothing && (estimate = report.usd)
    if estimate !== nothing || subscribed
        label = estimate === nothing ? "(sub)" : @sprintf("\$%.3f", estimate) * (subscribed ? " (sub)" : "")
        push!(parts, label)
    end
    window = get(report.windows, model_id, nothing)
    if window !== nothing
        tokens = model_id == report.model_id ? report.context_tokens : nothing
        percent = tokens === nothing ? "?" : @sprintf("%.1f%%", 100 * tokens / window)
        push!(parts, "$percent/$(formattokens(window))")
    end
    join(parts, ' ')
end

function terminalfooter(snapshot, settings)
    stats = terminalstats(snapshot, settings)
    model = settings === nothing ? "" : modeldescription(settings.model)
    join(filter(!isempty, (stats, model)), " | ")
end
