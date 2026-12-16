import Dates

cachepath(name, env=ENV) = joinpath(get(env, "XDG_CACHE_HOME", joinpath(homedir(), ".cache")), "jf", name)
pricecachepath(env=ENV) = cachepath("prices.json", env)
expires(policy, updated, success) = updated + (success ? policy.refresh_seconds : policy.retry_seconds)

@kwdef struct Pricing
    enabled::Bool = DEFAULTS.pricing.enabled
    endpoint::String = DEFAULTS.pricing.endpoint
    refresh_seconds::Int = DEFAULTS.pricing.refresh_seconds
    retry_seconds::Int = DEFAULTS.pricing.retry_seconds
    timeout_seconds::Int = DEFAULTS.pricing.timeout_seconds
    cache_path::String = pricecachepath()
end

pricing(values::NamedTuple) = pricing(Pricing(; values...))
function pricing(settings::Pricing)
    min(settings.refresh_seconds, settings.retry_seconds, settings.timeout_seconds) > 0 || throw(ArgumentError("Pricing intervals and timeout must be positive seconds."))
    settings
end

const Rate = Union{Nothing,USD}
const RATE_KEYS = ("prompt", "input_cache_read", "input_cache_write", "completion")
struct RateTier
    minimum::Int
    start::Int
    stop::Int
    days::Vector{String}
    rates::NTuple{4,Rate}
end

struct ModelPrice
    rates::NTuple{4,Rate}
    tiers::Vector{RateTier}
end

rate(value) = nothing
rate(value::AbstractString) = rate(tryparse(USD, value))
rate(value::Real) = isfinite(value) && value >= 0 ? USD(value) : nothing
rate(value::Bool) = nothing
rates(row) = map(key -> rate(get(row, key, nothing)), RATE_KEYS)
RateTier(row) = RateTier(get(row, "min_prompt_tokens", -1), get(row, "utc_start", 0), get(row, "utc_end", 2400), get(row, "utc_days", String[]), rates(row))
ModelPrice(row) = ModelPrice(rates(row), RateTier[RateTier(tier) for tier in get(row, "overrides", ())])

function priceindex(page)
    models = Dict{String,ModelPrice}()
    for row in page["data"]
        id = get(row, "id", nothing)
        data = get(row, "pricing", nothing)
        ismodelid(id) && data isa AbstractDict || continue
        prices = ModelPrice(data)
        (isnothing(first(prices.rates)) || isnothing(last(prices.rates))) && continue
        models[id] = prices
        slug = get(row, "canonical_slug", nothing)
        ismodelid(slug) && get!(models, slug, prices)
    end
    models
end

function matches(tier::RateTier, input, clock, day)
    inside = tier.start <= tier.stop ? tier.start <= clock < tier.stop : clock >= tier.start || clock < tier.stop
    input > tier.minimum && inside && (isempty(tier.days) || day in tier.days)
end

override(next, previous) = isnothing(next) ? previous : next

function cost(prices::ModelPrice, usage, written, utc)
    input, output, cached = get(usage, :input, 0), get(usage, :output, 0), get(usage, :cached, 0)
    tokens = (input - cached - written, cached, written, output)
    if minimum(tokens) >= 0 && any(!iszero, tokens)
        clock = 100 * Dates.hour(utc) + Dates.minute(utc)
        day = lowercase(Dates.dayname(utc))
        applicable = Iterators.filter(tier -> matches(tier, input, clock, day), prices.tiers)
        rates = foldl((base, tier) -> map(override, tier.rates, base), applicable; init=prices.rates)
        amounts = map((n, unit) -> iszero(n) ? zero(USD) : isnothing(unit) ? nothing : n * unit, tokens, rates)
        any(isnothing, amounts) ? nothing : sum(amounts)
    end
end

mutable struct PriceCache
    models::Dict{String,ModelPrice}
    next_check::typeof(time())
end

PriceCache() = PriceCache(Dict{String,ModelPrice}(), -Inf)
const PRICE_CACHES = Lockable(Dict{Tuple{String,String,Int,Int},Lockable{PriceCache,ReentrantLock}}())

function catalogueio(operation)
    try
        operation()
    catch error
        error isa InterruptException && rethrow()
        nothing
    end
end

readcache(parse, path) = isfile(path) ? catalogueio(() -> parse(JSON.parsefile(path))) : nothing
writecache(path, data) = atomicwrite(io -> JSON.print(io, data), path)

function fetchprices(settings)
    response = HTTP.get(settings.endpoint; connect_timeout=settings.timeout_seconds, request_timeout=settings.timeout_seconds,
        cookies=false, retry=false, redirect=false, status_exception=false)
    response.status == 200 ? JSON.parse(response.body) : nothing
end

function cachedprices(settings)
    page = readcache(identity, settings.cache_path)
    page isa AbstractDict && get(page, "endpoint", nothing) == settings.endpoint ? page : Dict{String,Any}()
end

function refresh!(cache::PriceCache, settings, now)
    saved = cachedprices(settings)
    models = catalogueio(() -> priceindex(saved))
    models === nothing || (cache.models = models)
    updated = get(saved, "updated", -Inf)
    expiry = max(expires(settings, updated, true), expires(settings, get(saved, "checked", -Inf), false))
    if models !== nothing && now < expiry
        cache.next_check = expiry
    else
        page = catalogueio(() -> fetchprices(settings))
        fresh = catalogueio(() -> priceindex(page))
        checked = time()
        succeeded = fresh !== nothing && !isempty(fresh)
        if succeeded
            cache.models = fresh
            updated = checked
        end
        cache.next_check = expires(settings, checked, succeeded)
        if !isempty(settings.cache_path)
            data = succeeded ? page["data"] : get(saved, "data", [])
            snapshot = Dict("endpoint" => settings.endpoint, "data" => data, "updated" => isfinite(updated) ? updated : 0, "checked" => checked)
            catalogueio(() -> writecache(settings.cache_path, snapshot))
        end
    end
    cache.models
end

function priceindex(settings::Pricing)
    key = (settings.endpoint, settings.cache_path, settings.refresh_seconds, settings.retry_seconds)
    cache = lock(caches -> get!(() -> Lockable(PriceCache()), caches, key), PRICE_CACHES)
    lock(cache) do entry
        now = time()
        now < entry.next_check ? entry.models : refresh!(entry, settings, now)
    end
end

catalogueid(namespace, id) = isempty(namespace) || occursin('/', id) ? id : "$namespace/$id"
priced(event, model, settings, started) = event
function priced(event::Union{FinalResponse,ToolRequests}, model, settings::Pricing, started)
    details = responseusage(event)
    protocol = Val(model.protocol)
    namespace = get(providersettings(protocol), :pricing_namespace, nothing)
    official = rstrip(model.endpoint, '/') == defaultendpoint(protocol)
    if settings.enabled && details.usd === nothing && namespace !== nothing && official && event.native isa NamedTuple &&
        get(event.usage, :input, 0) + get(event.usage, :output, 0) > 0
        models = priceindex(settings)
        requested = catalogueid(namespace, model.model)
        reported = get(event.native, :resolved_model, nothing)
        actual = ismodelid(reported) ? catalogueid(namespace, reported) : requested
        prices = get(models, actual, get(models, requested, nothing))
        estimate = prices === nothing ? nothing : cost(prices, event.usage, details.cache_write, Dates.unix2datetime(started))
        estimate === nothing ? event : modelreply(event.content, eventcalls(event), event.usage, merge(event.native, (; estimate)))
    else
        event
    end
end
