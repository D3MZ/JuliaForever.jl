using Printf: @sprintf

function formattokens(n)
    if n < 1_000
        string(n)
    elseif n < 10_000
        @sprintf("%.1fk", n / 1_000)
    elseif n < 1_000_000
        "$(round(Int, n / 1_000, RoundNearestTiesUp))k"
    elseif n < 10_000_000
        @sprintf("%.1fM", n / 1_000_000)
    else
        "$(round(Int, n / 1_000_000, RoundNearestTiesUp))M"
    end
end

function terminalcost(::Nothing, snapshot, settings, totals)
    estimate = get(totals, :cost, nothing)
    if snapshot.usage === nothing && settings !== nothing
        estimate = cost(settings.prices, totals)
    end
    estimate === nothing ? snapshot.report.usd : estimate
end

terminalcost(account::CostAccount, snapshot, settings, totals) = cost(account)

formatcost(amount) = 0 < amount < 1//1_000 ? @sprintf("\$%.6f", amount) : @sprintf("\$%.3f", amount)

terminalstats(snapshot, settings) = terminalstats(snapshot, settings, snapshot.usage)
terminalstats(snapshot, settings, usage::AbstractString) = usage

function terminalstats(snapshot, settings, usage)
    report = snapshot.report
    totals = something(snapshot.usage, report.totals)
    model = settings === nothing ? nothing : settings.model
    model_id = model === nothing ? report.model_id : model.model
    parts = String[]
    uncached = totals.input - totals.cached - report.cache_write
    for (prefix, n) in (("↑", uncached), ("↓", totals.output), ("R", totals.cached), ("W", report.cache_write))
        n > 0 && push!(parts, prefix * formattokens(n))
    end
    latest = report.latest
    if latest.input > 0 && totals.cached + report.cache_write > 0
        push!(parts, @sprintf("CH%.1f%%", 100 * latest.cached / latest.input))
    end
    estimate = terminalcost(get(snapshot, :account, nothing), snapshot, settings, totals)
    estimate === nothing || push!(parts, (model !== nothing && subscription(model) ? "≈" : "") * formatcost(estimate))
    window = get(report.windows, model_id, nothing)
    if window !== nothing
        tokens = model_id == report.model_id ? report.context_tokens : nothing
        percent = tokens === nothing ? "?" : @sprintf("%.1f%%", 100 * tokens / window)
        push!(parts, "$percent/$(formattokens(window))")
    end
    join(parts, ' ')
end

function terminalfooter(snapshot, settings, status, width)
    state = status == "Complete" ? "" : status
    stats = terminalstats(snapshot, settings)
    model = settings === nothing ? "" : modeldescription(settings.model)
    details = join(filter(!isempty, (stats, model)), " | ")
    room = width - textwidth(state) - 2 * !isempty(state)
    visible = textwidth(details) <= room ? details : fit((field => textwidth(field) for field in eachsplit(stats)), room)
    join(filter(!isempty, (state, visible)), "  ")
end
