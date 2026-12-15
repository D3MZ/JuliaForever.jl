module Cordis

# Pkg compares compatibility ranges on major/minor/patch, not prereleases.
VERSION >= v"1.14.0-beta2" || error("Cordis requires Julia 1.14.0-beta2 or later")

import Base: insert!
export η, twisted, track, recover, effect, executeeffects, ⋄, satisfies, classifychange, equivalent
export Component, Runtime, Context, Inactive, Reloading, Active, Unloading, Failed
export insert!, retire!, step!, settle!, isquiescent, active, targetbindings, hasdependents, precedence, support, provide, lookup, resolve, operate, use, effect!, notify!, isolate, intercept, reassignrealms!, serve
export Entry, Loader, reachablemodules, classifymodules, detectstaleentries, reconcile, reconcile!, reload!

struct Unfold{F,S}
    next::F
    state::S
end

Base.iterate(iterator::Unfold, state=iterator.state) = iterator.next(state)
Base.IteratorSize(::Type{<:Unfold}) = Base.SizeUnknown()
Base.IteratorEltype(::Type{<:Unfold}) = Base.EltypeUnknown()

"Paper §3.1.2, Theorem 10, p. 13: https://arxiv.org/pdf/2608.25512v1#page=13"
η(γ) = (γ, identity)

"Paper §3.1.1, Definition 1, Eq. (4): https://arxiv.org/pdf/2608.25512v1#page=9"
twisted((f₁, g₁), (f₂, g₂)) = (f₁ ∘ f₂, g₂ ∘ g₁)

"Paper §3.1.1, Definition 3, Eq. (6), with the forward result already evaluated: https://arxiv.org/pdf/2608.25512v1#page=10"
track((γ, φ), δ, g) = (δ, φ ∘ g)

"Paper §3.1.1, Definition 3, Eq. (6): https://arxiv.org/pdf/2608.25512v1#page=10"
track(f, g) = ((γ, φ),) -> track((γ, φ), f(γ), g)

"Paper §3.1.2, Definition 12, Eq. (14), forward projection: https://arxiv.org/pdf/2608.25512v1#page=13"
function track((γ, φ)::Tuple, eᵢ)
    γᵢ, gᵢ = eᵢ(γ)
    track((γ, φ), γᵢ, gᵢ)
end

"Paper §3.1.1, Definition 6, Eq. (9): https://arxiv.org/pdf/2608.25512v1#page=11"
recover((γ, φ)) = (φ(γ), identity)

"Paper §3.1.2, Definition 9, Eq. (13): https://arxiv.org/pdf/2608.25512v1#page=13"
⋄(f, g) = γ -> track(g(γ), f)

"Paper §3.1.2, Definition 12, Eq. (14): https://arxiv.org/pdf/2608.25512v1#page=13"
effect(e) = ((γ, φ),) -> begin
    δ, g = e(γ)
    (track((γ, φ), δ, g), track(g, first ∘ e))
end

"Paper §3.1.3, Definition 18, Eq. (18), finite sequence: https://arxiv.org/pdf/2608.25512v1#page=16"
executeeffects(γ₀, E::Tuple) = foldl(track, E; init=η(γ₀))

awaitresult(x) = x
awaitresult(t::Task) = fetch(t)
awaitinverse(g) = γ -> awaitresult(Base.invokelatest(g, γ))

function nexteffect(invoke, γ, i)
    δ, g, i = awaitresult(invoke(i, γ))
    ((δ, awaitinverse(g), i), (δ, i))
end

effectsteps(γ, i, enabled, invoke=Base.invokelatest) = Unfold(((γ, i),) -> enabled(i) ? nexteffect(invoke, γ, i) : nothing, (γ, i))

"Paper Algorithm 1 and Eq. (18), pp. 16, 59: https://arxiv.org/pdf/2608.25512v1#page=59"
executeeffects(γ, i::Function; guard=() -> true) = foldl((state, (δ, g, _)) -> track(state, δ, g), effectsteps(γ, i, i -> !isnothing(i) && guard(), (i, γ) -> i(γ)); init=η(γ))

"Paper §3.2.2, Eq. (22): https://arxiv.org/pdf/2608.25512v1#page=18"
satisfies(σ, d) = d ⊆ keys(σ)

"Paper §3.2.2, Definition 22, Eq. (24): https://arxiv.org/pdf/2608.25512v1#page=18"
classifychange(σ, σ′, d) = satisfies(σ′, d) - satisfies(σ, d)

"Paper §3.3.2, Definition 33, Eq. (34), with supplied key equivalences: https://arxiv.org/pdf/2608.25512v1#page=24"
equivalent(σ, σ′, S, equal=(k, v, v′) -> isequal(v, v′)) = all(k -> haskey(σ, k) == haskey(σ′, k), S) && all(k -> !haskey(σ, k) || equal(k, σ[k], σ′[k]), S)

"Paper §3.2.3, Definitions 24–27, Eqs. (25)–(28): https://arxiv.org/pdf/2608.25512v1#page=19"
mutable struct Scope
    parent::Union{Nothing,Scope}
    ρ::Dict{Symbol,Symbol}
    ι::Dict{Symbol,Any}
end

Scope(parent=nothing; ρ=Dict{Symbol,Symbol}(), ι=Dict{Symbol,Any}()) = Scope(parent, Dict{Symbol,Symbol}(pairs(ρ)), Dict{Symbol,Any}(pairs(ι)))
ancestors(parent, node) = Unfold(node -> isnothing(node) ? nothing : (node, parent(node)), node)
ancestors(s) = ancestors(s -> s.parent, s)

function realmowner(s::Scope, k)::Tuple{Symbol,Scope}
    r = get(s.ρ, k, nothing)
    isnothing(r) && !isnothing(s.parent) ? realmowner(s.parent, k) : (something(r, k), s)
end

realm(s, k) = first(realmowner(s, k))

metadata(::Nothing, k, μ, combine, ε) = μ
function metadata(s::Scope, k, μ, combine::C, ε) where C
    ν = get(s.ι, k, ε)
    combine(metadata(s.parent, k, μ, combine, ε), ν)
end

struct Context{R}
    runtime::R
    id::Union{Nothing,Symbol}
    scope::Scope
end

"Paper §3.2.3, Definition 25, Eq. (26): https://arxiv.org/pdf/2608.25512v1#page=20"
isolate(γ::Context, k, r=gensym(k)) = Context(γ.runtime, γ.id, Scope(γ.scope; ρ=Dict(k => r)))

"Paper §3.2.3, Definition 27, Eq. (28): https://arxiv.org/pdf/2608.25512v1#page=20"
intercept(γ::Context, k, ν) = Context(γ.runtime, γ.id, Scope(γ.scope; ι=Dict(k => ν)))

"Paper §3.3.1, Definition 29, Eq. (30), binding and operation interface: https://arxiv.org/pdf/2608.25512v1#page=21"
mutable struct Binding{P,C,E}
    provider::Symbol
    v::Any
    ψ::P
    combine::C
    ε::E
end

specification(d::Tuple) = Dict{Symbol,Any}(k => (;) for k in d)
specification(d::Union{NamedTuple,AbstractDict}) = Dict{Symbol,Any}(pairs(d))

"Paper §4.1, Definition 48, Eq. (42): https://arxiv.org/pdf/2608.25512v1#page=31"
Component(; dependencies=(), provisions=(), effects::Union{Tuple,Nothing,Function}=()) = (; dependencies=specification(dependencies), provisions=Tuple(provisions), effects)

"Paper §3.1.3, Definitions 17–18, continuation form: https://arxiv.org/pdf/2608.25512v1#page=15"
mutable struct Program{E,S}
    initial::E
    state::S
end

Program(E::Tuple) = Program(E, 1)
Program(::Nothing) = Program(())
Program(i::Function) = Program{typeof(i),Union{Nothing,Function}}(i, i)
ready(p::Program{<:Tuple}) = p.state <= length(p.initial)
ready(p::Program) = !isnothing(p.state)
reset!(p::Program{<:Tuple}) = (p.state = 1)
reset!(p::Program) = (p.state = p.initial)

record!(G, g::Function) = push!(G, g)
record!(G, ::typeof(identity)) = G
record!(G, g) = push!(G, γ -> g(γ))
recovery(E::Tuple) = sizehint!(Function[], length(E))
recovery(E) = Function[]

continuation(p::Program{<:Tuple}) = p.initial[p.state]
continuation(p::Program) = p.state
programresult(p::Program{<:Tuple}, (δ, g)) = (δ, g, p.state + 1)
programresult(p::Program, result) = result

function advance!(p::Program, γ, G)
    δ, g, state = programresult(p, awaitresult(Base.invokelatest(continuation(p), γ)))
    record!(G, g)
    p.state = state
    δ
end

replay(γ, G) = foldl((δ, g) -> awaitresult(Base.invokelatest(g, δ)), Iterators.reverse(G); init=γ)

mutable struct Disposer <: Function
    inverses::Vector{Function}
    armed::Bool
end

function (d::Disposer)(γ)
    d.armed || return γ
    d.armed = false
    replay(γ, d.inverses)
end

@enum Phase Inactive Reloading Active Unloading Failed

"Paper §4.1, Definition 49, Eqs. (43)–(44), and §4.4 failure extension: https://arxiv.org/pdf/2608.25512v1#page=32"
mutable struct Fiber{R}
    id::Symbol
    parent::Union{Nothing,Symbol}
    dependencies::Dict{Symbol,Any}
    provisions::Tuple{Vararg{Symbol}}
    program::Program
    scope::Scope
    bindings::Dict{Symbol,Binding}
    retired::Bool
    phase::Phase
    committed::Dict{Symbol,Binding}
    target::Union{Nothing,Dict{Symbol,Binding}}
    targetbuffer::Dict{Symbol,Binding}
    recovery::Vector{Function}
    context::Context{R}
    failure::Union{Nothing,Base.CapturedException}
end

"Paper §4.1, Definition 50, Eq. (45): https://arxiv.org/pdf/2608.25512v1#page=32"
struct Runtime
    fibers::Dict{Symbol,Fiber{Runtime}}
    order::Vector{Symbol}
    scope::Scope
    published::Dict{Tuple{Symbol,Symbol},Binding}
end

Runtime() = Runtime(Dict{Symbol,Fiber{Runtime}}(), Symbol[], Scope(), Dict{Tuple{Symbol,Symbol},Binding}())
Context(R::Runtime) = Context(R, nothing, R.scope)
context(R, f) = Context(R, f.id, f.scope)
fibers(R) = (R.fibers[n] for n in R.order)
active(R) = [f for f in fibers(R) if f.phase === Active]
installed(f) = f.phase ∈ (Reloading, Active, Unloading)
bindingkey(f, k) = (k, realm(f.scope, k))
bindingpairs(f::Fiber) = (Pair{Tuple{Symbol,Symbol},Binding}(bindingkey(f, k), b) for (k, b) in f.bindings)

"Paper §4.1, Eq. (46), published coeffect projection: https://arxiv.org/pdf/2608.25512v1#page=33"
activebindings!(σ, R) = foldl(push!, Iterators.flatten(bindingpairs(f) for f in fibers(R) if f.phase === Active); init=empty!(σ))
activebindings(R) = copy(R.published)
published!(R) = activebindings!(R.published, R)

"Paper §4.2.2, Definition 53, Eq. (48): https://arxiv.org/pdf/2608.25512v1#page=35"
function targetbindings!(T, f, σ)
    f.retired && return nothing
    isempty(T) || empty!(T)
    for k in keys(f.dependencies)
        b = get(σ, (k, realm(f.scope, k)), nothing)
        isnothing(b) && return nothing
        T[k] = b
    end
    T
end

targetbindings(R, f, σ=R.published) = targetbindings!(Dict{Symbol,Binding}(), f, σ)

"Paper §4.2.2, Definition 54, Eq. (50): https://arxiv.org/pdf/2608.25512v1#page=36"
hasdependents(R, n) = any(f -> f.id != n && installed(f) && any(b -> b.provider == n, values(f.committed)), fibers(R))

"Paper §4.2.2, Definition 53, Eq. (49), and §4.4: https://arxiv.org/pdf/2608.25512v1#page=35"
isquiescent(R) = all(f -> f.phase === Failed || (f.phase === Inactive && isnothing(f.target)) || (f.phase === Active && f.target == f.committed), fibers(R))

"Paper Algorithm 5, lines 1–5, target refresh: https://arxiv.org/pdf/2608.25512v1#page=62"
refresh!(R, f, σ=R.published) = (f.target = targetbindings!(f.targetbuffer, f, σ); f)

"Paper Algorithm 3, reactive notification: https://arxiv.org/pdf/2608.25512v1#page=61"
notifications(γ, K) = (refresh!(γ.runtime, f).id for f in fibers(γ.runtime) if any(k -> haskey(f.dependencies, k) && realm(f.scope, k) == realm(γ.scope, k), K))
notifytargets!(γ::Context, K, ::Nothing) = isempty(K) ? nothing : foreach(identity, notifications(γ, K))
notifytargets!(γ::Context, K, ids) = isempty(K) ? ids : foldl(push!, notifications(γ, K); init=ids)

notify!(γ::Context, K, ids=Symbol[]) = (published!(γ.runtime); notifytargets!(γ, K, ids))

function notifybinding!(R, f, k)
    f.phase === Active || return nothing
    key = (k, realm(f.scope, k))
    b = get(f.bindings, k, nothing)
    isnothing(b) ? delete!(R.published, key) : (R.published[key] = b)
    notifytargets!(context(R, f), (k,), nothing)
end

"Paper O-Insert and §4.4, single-source provisions within realms: https://arxiv.org/pdf/2608.25512v1#page=34"
provisions(R) = ((k, realm(f.scope, k)) for f in fibers(R) for k in f.provisions)

"Paper O-Insert, p. 34: https://arxiv.org/pdf/2608.25512v1#page=34"
function insert!(γ::Context, c; id=gensym(:fiber), scope=Scope(γ.scope))
    R = γ.runtime
    id ∉ keys(R.fibers) || throw(ArgumentError("Duplicate fiber identity"))
    (isnothing(γ.id) || haskey(R.fibers, γ.id)) || throw(ArgumentError("Parent fiber does not exist"))
    P = ((k, realm(scope, k)) for k in c.provisions)
    (allunique(P) && isdisjoint(P, provisions(R))) || throw(ArgumentError("Conflicting provisions in one realm"))
    committed = sizehint!(Dict{Symbol,Binding}(), length(c.dependencies))
    targetbuffer = sizehint!(Dict{Symbol,Binding}(), length(c.dependencies))
    bindings = sizehint!(Dict{Symbol,Binding}(), length(c.provisions))
    f = Fiber(id, γ.id, c.dependencies, c.provisions, Program(c.effects), scope, bindings, false, Inactive, committed, nothing, targetbuffer, recovery(c.effects), Context(R, id, scope), nothing)
    R.fibers[id] = f
    push!(R.order, id)
    refresh!(R, f)
    id
end

"Paper O-Retire, p. 34: https://arxiv.org/pdf/2608.25512v1#page=34"
retire!(R::Runtime, f::Fiber) = (f.retired = true; f.target = nothing; f.id)
retire!(R::Runtime, n::Symbol) = retire!(R, R.fibers[n])

"Paper Definition 52 and Algorithm 4, pp. 35, 62: https://arxiv.org/pdf/2608.25512v1#page=62"
function use(γ::Context, c; id=gensym(:fiber))
    insert!(γ, c; id)
    f = γ.runtime.fibers[id]
    (γ, δ -> (retire!(γ.runtime, f); δ), id)
end

"Paper Algorithm 2, get/set, and Eq. (26): https://arxiv.org/pdf/2608.25512v1#page=60"
provide(k, v; ψ=(v, μ) -> v, combine=merge, ε=(;)) = γ -> begin
    R = γ.runtime
    f = R.fibers[γ.id]
    (k ∈ f.provisions && realm(f.scope, k) == realm(γ.scope, k)) || throw(ArgumentError("Undeclared provision: $k"))
    !haskey(f.bindings, k) || throw(ArgumentError("Duplicate binding: $k"))
    f.bindings[k] = Binding(f.id, v, ψ, combine, ε)
    notifybinding!(R, f, k)
    (γ, δ -> (delete!(f.bindings, k); notifybinding!(R, f, k); δ))
end

"Paper §3.2.3, Definition 27, metadata merge and access: https://arxiv.org/pdf/2608.25512v1#page=20"
readbinding(γ, k, b::Binding, μ=b.ε) = readbinding(γ.scope, k, b.v, μ, b.ψ, b.combine, b.ε)
readbinding(s, k, v, μ, ψ::P, combine::C, ε) where {P,C} = ψ(v, metadata(s, k, μ, combine, ε))

"Paper Algorithm 2, reflective coeffect access: https://arxiv.org/pdf/2608.25512v1#page=60"
lookup(γ::Context, k) = readbinding(γ, k, γ.runtime.published[(k, realm(γ.scope, k))])
Base.haskey(γ::Context, k) = haskey(γ.runtime.published, (k, realm(γ.scope, k)))

"Paper Algorithm 6, committed-view ancestor resolution: https://arxiv.org/pdf/2608.25512v1#page=64"
function resolvebinding(γ::Context, k)
    owner = last(realmowner(γ.scope, k))
    for n in ancestors(n -> γ.runtime.fibers[n].parent, γ.id)
        f = γ.runtime.fibers[n]
        owner === last(realmowner(f.scope, k)) || throw(KeyError(k))
        haskey(f.dependencies, k) && return (get(() -> throw(ArgumentError("Inactive dependency: $k")), f.committed, k), f.dependencies[k])
        haskey(f.bindings, k) && return (f.bindings[k], f.bindings[k].ε)
    end
    throw(KeyError(k))
end

"Paper Algorithm 6, and Eq. (28): https://arxiv.org/pdf/2608.25512v1#page=64"
resolve(γ::Context, k) = readbinding(γ, k, resolvebinding(γ, k)...)

"Paper §3.3.1, Definition 29, Eq. (31), operation lift: https://arxiv.org/pdf/2608.25512v1#page=22"
function operate(γ::Context, k, a, x)
    b, _ = resolvebinding(γ, k)
    v, g, outcome = a(x)(b.v)
    b.v = v
    (γ, δ -> (b.v = g(b.v); δ), outcome)
end

"Paper Algorithm 1, tracked effect group and selective disposer: https://arxiv.org/pdf/2608.25512v1#page=59"
function effect!(γ::Context, E; guard=() -> true)
    f = γ.runtime.fibers[γ.id]
    dispose = Disposer(recovery(E), true)
    record!(f.recovery, dispose)
    p = Program(E)
    while dispose.armed && guard() && ready(p)
        γ = advance!(p, γ, dispose.inverses)
    end
    dispose
end

"Paper L-Begin, p. 36: https://arxiv.org/pdf/2608.25512v1#page=36"
function beginactivation!(R, f)
    f.committed, f.targetbuffer = f.targetbuffer, f.committed
    reset!(f.program)
    f.context = context(R, f)
    empty!(f.recovery)
    f.phase = Reloading
end

"Paper L-Leave/L-Divert, p. 37: https://arxiv.org/pdf/2608.25512v1#page=37"
function begindeactivation!(R, f)
    published = f.phase === Active
    f.phase = Unloading
    published || return nothing
    foreach(k -> delete!(R.published, bindingkey(f, k)), keys(f.bindings))
    notifytargets!(context(R, f), keys(f.bindings), nothing)
end

"Paper L-Iter/L-Finish and §4.4 failure/asynchrony, pp. 36, 55–56: https://arxiv.org/pdf/2608.25512v1#page=36"
function advanceactivation!(R, f)
    try
        ready(f.program) && (f.context = advance!(f.program, f.context, f.recovery))
    catch exception
        f.failure = Base.CapturedException(exception, catch_backtrace())
        begindeactivation!(R, f)
    end
    if f.phase === Reloading && f.target != f.committed
        begindeactivation!(R, f)
    elseif f.phase === Reloading && !ready(f.program)
        f.phase = Active
        foldl(push!, bindingpairs(f); init=R.published)
        notifytargets!(context(R, f), keys(f.bindings), nothing)
    end
end

"Paper L-Unload, p. 37, and §4.4 failure extension: https://arxiv.org/pdf/2608.25512v1#page=37"
function unload!(R, f)
    f.context = replay(f.context, f.recovery)
    empty!(f.recovery)
    empty!(f.committed)
    f.phase = isnothing(f.failure) ? Inactive : Failed
end

"Paper O-Remove, p. 34: https://arxiv.org/pdf/2608.25512v1#page=34"
removable(R, f) = f.retired && f.phase ∈ (Inactive, Failed) && isempty(f.bindings) && all(child -> child.parent != f.id, fibers(R))
removefiber!(R, f) = (delete!(R.fibers, f.id); filter!(!=(f.id), R.order))

"Paper §4.2, nine transition rules; Algorithm 5, pp. 62–63: https://arxiv.org/pdf/2608.25512v1#page=34"
const transitionrules = (
    ((R, f) -> f.phase ∈ (Active, Reloading) && f.target != f.committed, begindeactivation!),
    ((R, f) -> f.phase === Unloading && !hasdependents(R, f.id), unload!),
    ((R, f) -> f.phase === Reloading, advanceactivation!),
    ((R, f) -> f.phase === Inactive && !isnothing(f.target), beginactivation!),
    (removable, removefiber!)
)

step!(R::Runtime) = step!(R, transitionrules)
step!(R, ::Tuple{}) = false
function step!(R, rules::Tuple)
    enabled, action = first(rules)
    next = iterate(Iterators.filter(f -> enabled(R, f), fibers(R)))
    isnothing(next) ? step!(R, Base.tail(rules)) : (action(R, first(next)); true)
end

"Paper §4.3.4, Definition 72, Eq. (59), with realm-qualified keys: https://arxiv.org/pdf/2608.25512v1#page=49"
precedence(m::Fiber, n::Fiber) = !isdisjoint(((k, realm(m.scope, k)) for k in m.provisions), ((k, realm(n.scope, k)) for k in keys(n.dependencies)))

"Paper §4.3.5, Definition 74, Eq. (62), finite least support fixed point: https://arxiv.org/pdf/2608.25512v1#page=51"
function support(R::Runtime)
    F = fibers(R)
    providers = Dict{Tuple{Symbol,Symbol},Symbol}((k, realm(f.scope, k)) => f.id for f in F for k in f.provisions)
    dependents = Dict{Symbol,Vector{Symbol}}()
    pending = Dict{Symbol,Int}()

    for f in F
        f.retired && continue
        pending[f.id] = length(f.dependencies) + !isnothing(f.parent)
        for k in keys(f.dependencies)
            provider = get(providers, (k, realm(f.scope, k)), nothing)
            isnothing(provider) || push!(get!(() -> Symbol[], dependents, provider), f.id)
        end
        isnothing(f.parent) || push!(get!(() -> Symbol[], dependents, f.parent), f.id)
    end

    supported = Set{Symbol}()
    ready = Symbol[n for (n, count) in pending if iszero(count)]
    while !isempty(ready)
        n = pop!(ready)
        push!(supported, n)
        for m in get(dependents, n, ())
            pending[m] -= 1
            iszero(pending[m]) && push!(ready, m)
        end
    end
    supported
end

"Paper §4.3.4, Theorem 73, quiescence under its finiteness/acyclicity hypotheses: https://arxiv.org/pdf/2608.25512v1#page=49"
function settle!(R::Runtime)
    foreach(identity, Unfold(R -> step!(R) ? (R, R) : nothing, R))
    R
end

"Paper Algorithm 7, derived realm migration, Eqs. (25), (64): https://arxiv.org/pdf/2608.25512v1#page=66"
function reassignrealms!(γ::Context, ρ′)
    R = γ.runtime
    F = fibers(R)
    T = [isnothing(f.target) ? nothing : copy(f.target) for f in F]
    ρ = γ.scope.ρ
    ρ′ = Dict{Symbol,Symbol}(pairs(ρ′))
    K = union(keys(ρ), keys(ρ′))
    before = Dict(k => realm(γ.scope, k) for k in K)
    γ.scope.ρ = ρ′
    Δ = filter(k -> before[k] != realm(γ.scope, k), K)
    if !allunique(provisions(R))
        γ.scope.ρ = ρ
        throw(ArgumentError("Realm reassignment conflicts with an existing provision"))
    end
    σ = published!(R)
    foreach(f -> refresh!(R, f, σ), F)
    (; keys=Δ, affected=[f.id for (f, T₀) in zip(F, T) if f.target != T₀])
end

"Paper §4.2, orchestration inputs and lifecycle settlement: https://arxiv.org/pdf/2608.25512v1#page=34"
function serve(R::Runtime, updates, publish=identity)
    foreach(updates) do update
        Base.invokelatest() do
            update(R)
            settle!(R)
            publish(active(R))
        end
    end
    R
end

imports(I::AbstractDict, u) = get(I, u, ())
imports(I, u) = I(u)

"Paper Algorithm 9, get_dependencies, transitive reachability excluding declined nodes: https://arxiv.org/pdf/2608.25512v1#page=68"
modulekeytype(I) = Any
modulekeytype(I::AbstractDict{T}) where T = T

reachablemodules(I, roots, X) = reachablemodules(I, roots, X, modulekeytype(I))
reachablemodules(I, roots, X, ::Type{T}) where T = reachablemodules!(Set{T}(), T[], I, roots, X)

function reachablemodules!(reachable, pending, I, roots, X)
    empty!(reachable)
    append!(pending, roots)
    traversal = Unfold(stack -> isempty(stack) ? nothing : (pop!(stack), stack), pending)
    for moduleurl in Iterators.filter(u -> u ∉ reachable && u ∉ X, traversal)
        push!(reachable, moduleurl)
        append!(pending, imports(I, moduleurl))
    end
    reachable
end

"Paper Algorithm 8, fixed-point module classification: https://arxiv.org/pdf/2608.25512v1#page=67"
function reverseimports(I, nodes, allowed::Set{T}) where T
    dependents = Dict{T,Vector{T}}()
    for u in nodes, v in imports(I, u)
        v ∈ allowed && push!(get!(() -> T[], dependents, v), u)
    end
    dependents
end

function classifymodules(stashed, externals, I)
    B, X = Set(stashed), Set(externals)
    P = reachablemodules(I, (v for u in B for v in imports(I, u)), B ∪ X)
    B = reachablemodules(reverseimports(I, P, B ∪ P), B, ())
    (B, X ∪ setdiff!(P, B))
end

"Paper Algorithm 9, stale-entry detection: https://arxiv.org/pdf/2608.25512v1#page=68"
function detectstaleentries(entries, B, X, I)
    T = typejoin(eltype(B), modulekeytype(I))
    accepted = Set{T}(B)
    reachable = Set{T}()
    pending = T[]
    stale = Vector{eltype(entries)}()
    for entry in entries
        reachablemodules!(reachable, pending, I, (entry.url,), X)
        isdisjoint(reachable, accepted) && continue
        union!(accepted, reachable)
        push!(stale, entry)
    end
    (accepted, Tuple(stale))
end

"Paper §5.2.1, Definition 81, declarative entry: https://arxiv.org/pdf/2608.25512v1#page=65"
Entry(id, url, config=(;); ρ=Dict{Symbol,Symbol}(), ι=Dict{Symbol,Any}(), disabled=false) = (; id, url=isnothing(url) ? nothing : String(url), config, ρ, ι, disabled)

"Paper §5.2.1, keyed configuration reconciliation: https://arxiv.org/pdf/2608.25512v1#page=65"
function reconcile(A, C; key=e -> e.id, same=(==))
    a, c = Dict(key(e) => e for e in A), Dict(key(e) => e for e in C)
    changed(entries, e, id=key(e)) = !haskey(entries, id) || !same(entries[id], e)
    (; removed=Tuple(e for e in A if changed(c, e)), added=Tuple(e for e in C if changed(a, e)))
end

"""
    reconcile!(component, context::Context, current, desired; same=isequal)

Reconcile in-memory components described by two symbol-keyed collections.
Keys are fiber IDs; `component(key, value)` builds a `Component` only for
new or changed entries. Return `(removed, added)` tuples of key-value pairs.

`current` must describe the fibers managed by the caller. Desired fiber IDs
and provisions must not conflict with unmanaged fibers. This uses the serial
runtime's lifecycle rules and is not a rollback transaction.
"""
function reconcile!(component, γ::Context, current, desired; same=isequal)
    changes = reconcile(pairs(current), pairs(desired); key=first, same=(a, b) -> same(last(a), last(b)))
    (; removed, added) = changes
    components = map(entry -> component(first(entry), last(entry)), added)
    R = γ.runtime
    foreach(entry -> retire!(R, first(entry)), removed)
    isempty(removed) || settle!(R)
    foreach((entry, c) -> insert!(γ, c; id=first(entry)), added, components)
    isempty(added) || settle!(R)
    changes
end

# This directive has no global references. Reuse its lowered form, but apply
# it separately to each fresh module.
const latency_policy = Meta.lower(@__MODULE__, :(Base.Experimental.@compiler_options compile=min))
latencymodule!(m::Module) = Core.eval(m, latency_policy)

mutable struct Loader{I,F}
    runtime::Runtime
    imports::I
    cache::Dict{String,Module}
    entries::Dict{Symbol,NamedTuple}
    instances::Dict{Symbol,Symbol}
    configuremodule!::F
    generation::Int
end

Loader(I; runtime=Runtime(), cache=Dict{String,Module}(), configuremodule! = latencymodule!) = Loader(runtime, I, cache, Dict{Symbol,NamedTuple}(), Dict{Symbol,Symbol}(), configuremodule!, 0)

const sourceresult = gensym(:result)

"Paper §5.2.2, Algorithm 10, Julia realization of a versioned module cache: https://arxiv.org/pdf/2608.25512v1#page=69"
loadmodule!(L::Loader, cache, url) = get(cache, url) do
    m = Module(gensym(:CordisSource))
    cache[url] = m
    L.configuremodule!(m)
    # The bindings already have values; only the file needs source evaluation.
    Core.declare_const(m, :Cordis, @__MODULE__)
    for u in imports(L.imports, url)
        dependency = loadmodule!(L, cache, u)
        name = Symbol(first(splitext(basename(u))))
        Core.declare_const(m, name, dependency)
    end
    Core.declare_const(m, sourceresult, Base.include(m, url))
    m
end

entrycomponent(L::Loader, cache, entry) = entrycomponent(L, cache, entry.url, entry.config)
entrycomponent(L, cache, ::Nothing, component) = component
entrycomponent(L, cache, url, config) = Base.invokelatest((m, config) -> getfield(m, :component)(config), loadmodule!(L, cache, url), config)

function instantiateentry!(L, entry, c)
    scope = Scope(L.runtime.scope; ρ=entry.ρ, ι=entry.ι)
    id = isnothing(entry.url) ? entry.id : gensym(:fiber)
    L.instances[entry.id] = insert!(Context(L.runtime), c; scope, id)
end

function retireentries!(L, entries)
    R = L.runtime
    N = (L.instances[e.id] for e in entries if haskey(L.instances, e.id) && haskey(R.fibers, L.instances[e.id]))
    foreach(n -> retire!(R, n), N)
    settle!(R)
    foreach(e -> delete!(L.instances, e.id), entries)
end

function mount!(L, entries, components)
    foreach((e, c) -> instantiateentry!(L, e, c), entries, components)
    settle!(L.runtime)
end

function replaceentries!(L, removed, added, cache)
    enabled = filter(e -> !e.disabled, added)
    components = map(e -> entrycomponent(L, cache, e), enabled)
    retireentries!(L, removed)
    try
        mount!(L, enabled, components)
        for id in values(L.instances)
            f = L.runtime.fibers[id]
            f.phase === Failed && throw(f.failure)
        end
    catch
        retireentries!(L, enabled)
        for id in values(L.instances)
            f = L.runtime.fibers[id]
            if f.phase === Failed
                f.failure = nothing
                f.phase = Inactive
                refresh!(L.runtime, f)
            end
        end
        previous = filter(e -> !e.disabled, removed)
        mount!(L, previous, map(e -> entrycomponent(L, L.cache, e), previous))
        rethrow()
    end
    foreach(e -> delete!(L.entries, e.id), removed)
    foreach(e -> (L.entries[e.id] = e), added)
    L.cache = cache
    L.generation += 1
end

"Paper §5.2.1 and §4.4, configuration revision as retire/remove/reinsert: https://arxiv.org/pdf/2608.25512v1#page=65"
function reconcile!(L::Loader, C)
    (; removed, added) = reconcile(values(L.entries), C)
    isempty(removed) && isempty(added) || replaceentries!(L, collect(NamedTuple, removed), collect(NamedTuple, added), copy(L.cache))
    L
end

"Paper Algorithm 10, transactional module reload: https://arxiv.org/pdf/2608.25512v1#page=69"
function reload!(L::Loader, stashed; externals=Set{String}())
    B, X = classifymodules(stashed, externals, L.imports)
    sources = Iterators.filter(e -> !isnothing(e.url), values(L.entries))
    B, stale = detectstaleentries(sources, B, X, L.imports)
    cache = copy(L.cache)
    foreach(u -> delete!(cache, u), B)
    isempty(stale) || replaceentries!(L, stale, stale, cache)
    stale
end

end
