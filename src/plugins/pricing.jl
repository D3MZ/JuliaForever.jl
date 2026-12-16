import Dates

cachepath(name, env=ENV) = joinpath(get(env, "XDG_CACHE_HOME", joinpath(homedir(), ".cache")), "jf", name)
pricecachepath(env=ENV) = cachepath("prices.json", env)

@kwdef struct Pricing
    enabled::Bool = DEFAULTS.pricing.enabled
    endpoint::String = DEFAULTS.pricing.endpoint
    refresh_seconds::Int = DEFAULTS.pricing.refresh_seconds
    timeout_seconds::Int = DEFAULTS.pricing.timeout_seconds
    cache_path::String = pricecachepath()
end

pricing(values::NamedTuple) = Pricing(; values...)
pricing(settings::Pricing) = settings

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

rate(::Nothing) = nothing
rate(value::AbstractString) = rate(parse(USD, value))
rate(value::Real) = value < 0 ? nothing : USD(value)
rates(row) = map(key -> rate(get(row, key, nothing)), RATE_KEYS)
RateTier(row) = RateTier(get(row, "min_prompt_tokens", -1), get(row, "utc_start", 0), get(row, "utc_end", 2400), get(row, "utc_days", String[]), rates(row))
ModelPrice(row) = ModelPrice(rates(row), RateTier[RateTier(tier) for tier in get(row, "overrides", ())])

function priceindex(page)
    models = Dict{String,ModelPrice}()
    priced = Iterators.filter(row -> ismodelid(row["id"]) && get(row, "pricing", nothing) isa AbstractDict, page["data"])
    for row in priced
        prices = ModelPrice(row["pricing"])
        if !isnothing(first(prices.rates)) && !isnothing(last(prices.rates))
            models[row["id"]] = prices
            slug = get(row, "canonical_slug", nothing)
            ismodelid(slug) && get!(models, slug, prices)
        end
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
const PRICE_CACHES = Lockable(Dict{Tuple{String,String,Int},Lockable{PriceCache,ReentrantLock}}())

readcache(parse, path) = isfile(path) ? parse(JSON.parsefile(path)) : nothing
writecache(path, data) = atomicwrite(io -> JSON.print(io, data), path)

function fetchprices(settings)
    response = HTTP.get(settings.endpoint; connect_timeout=settings.timeout_seconds, request_timeout=settings.timeout_seconds,
        cookies=false, retry=false, redirect=false)
    JSON.parse(String(response.body))
end

function cachedprices(settings)
    page = readcache(identity, settings.cache_path)
    page !== nothing && page["endpoint"] == settings.endpoint ? page : nothing
end

function refresh!(cache::PriceCache, settings, now)
    saved = cachedprices(settings)
    if !isnothing(saved) && now < saved["updated"] + settings.refresh_seconds
        cache.models = priceindex(saved)
        cache.next_check = saved["updated"] + settings.refresh_seconds
    else
        page = fetchprices(settings)
        cache.models = priceindex(page)
        cache.next_check = now + settings.refresh_seconds
        if !isempty(settings.cache_path)
            writecache(settings.cache_path, (; endpoint=settings.endpoint, data=page["data"], updated=now))
        end
    end
    cache.models
end

function priceindex(settings::Pricing)
    key = (settings.endpoint, settings.cache_path, settings.refresh_seconds)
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
