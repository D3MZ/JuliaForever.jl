@kwdef struct PairingSettings
    enabled::Bool = true
    invite_seconds::Int = 180
    presence_seconds::Int = 75
    connect_seconds::Int = 5
    bind::String = ""
    host::String = ""
    port::Int = 8443
    certificate::String = ""
    haproxy::String = "haproxy"
    qrencode::String = "qrencode"
end

@enum PairDevice PairBrowser PairPhone

struct PairEndpoint
    device::PairDevice
    authority::String
    origin::String
    cookie::String
    gateway::String
end

struct PairInvite
    session::Symbol
    key::String
    expires::UInt64
    url::String
    qr::Vector{String}
end

struct PairGrant
    id::Int
    session::Symbol
    device::PairDevice
    control::Bool
end

struct PairPresence
    id::Int
    device::String
    control::Bool
    connected::Bool
end

struct PairView
    browser::Union{Nothing,PairInvite}
    phone::Union{Nothing,PairInvite}
    status::String
    devices::Vector{PairPresence}
end
PairView() = PairView(nothing, nothing, "", PairPresence[])

mutable struct PairState
    phone::String
    endpoints::Dict{PairDevice,PairEndpoint}
    invites::Dict{PairDevice,PairInvite}
    grants::Dict{String,PairGrant}
    connections::Dict{Int,Int}
    serial::Int
    generation::Int
    expiry::Union{Nothing,Timer}
    terminal::Union{Nothing,Symbol}
end

struct Pairing{F}
    settings::PairingSettings
    state::Base.Lockable{PairState,ReentrantLock}
    changed::F
end

Pairing(settings, changed) = Pairing(settings, Base.Lockable(PairState("", Dict(), Dict(), Dict(), Dict(), 0, 0, nothing, nothing)), changed)

function viewpair!(pair::Pairing, session)
    previous = lock(pair.state) do state
        before = state.terminal
        state.terminal = session
        before
    end
    previous === nothing || pair.changed(previous)
    pair.changed(session)
    nothing
end

pairtoken() = base64url(rand(RandomDevice(), UInt8, 24))
pairkey(token) = bytes2hex(sha256(token))
pairtokenformat(token) = occursin(r"\A[A-Za-z0-9_-]{32}\z", token)
pairdevice(device) = device === PairPhone ? "Phone" : "Browser"

function pairendpoint!(pair, device, authority, gateway="")
    scheme, prefix = device === PairPhone ? ("https", "__Host-jf-") : ("http", "jf-")
    endpoint = PairEndpoint(device, authority, "$scheme://$authority", prefix * pairtoken(), gateway)
    lock(state -> state.endpoints[device] = endpoint, pair.state)
    nothing
end

function phoneerror!(pair, session, status)
    lock(pair.state) do state
        state.phone = status
        pop!(state.endpoints, PairPhone, nothing)
        pop!(state.invites, PairPhone, nothing)
        filter!(entry -> last(entry).device !== PairPhone, state.grants)
    end
    pair.changed(session)
    nothing
end

function pairqr(executable, url)
    output = read(pipeline(`$executable -t ASCII -m 4 -o -`; stdin=IOBuffer(url), stderr=devnull), String)
    rows = split(chomp(output), '\n')
    # qrencode's ASCII output uses two columns per module. Pack two rows per cell.
    [String([(' ', '▀', '▄', '█')[1 + (rows[y][x] == '#') + 2 * (y < length(rows) && rows[y + 1][x] == '#')] for x in 1:2:length(rows[y])]) for y in 1:2:length(rows)]
end

function PairInvite(endpoint, session, settings)
    token = pairtoken()
    url = "$(endpoint.origin)/#pair=$token"
    qr = endpoint.device === PairPhone ? pairqr(settings.qrencode, url) : String[]
    PairInvite(session, pairkey(token), time_ns() + UInt64(settings.invite_seconds) * 1_000_000_000, url, qr)
end

function tryinvite(pair, endpoint, session)
    try
        PairInvite(endpoint, session, pair.settings)
    catch error
        error isa InterruptException && rethrow()
        endpoint.device === PairPhone || rethrow()
        phoneerror!(pair, session, "Phone: qrencode could not generate the invite.")
        nothing
    end
end

function invite!(pair, session)
    generation, endpoints = lock(pair.state) do state
        state.generation += 1
        empty!(state.invites)
        state.generation, collect(values(state.endpoints))
    end
    invites = Dict{PairDevice,PairInvite}()
    for endpoint in endpoints
        invite = tryinvite(pair, endpoint, session)
        invite === nothing || (invites[endpoint.device] = invite)
    end
    lock(pair.state) do state
        if state.generation == generation
            state.invites = filter(entry -> haskey(state.endpoints, first(entry)), invites)
            state.expiry === nothing || close(state.expiry)
            state.expiry = Timer(_ -> pair.changed(session), pair.settings.invite_seconds)
        end
    end
    pair.changed(session)
    nothing
end

function redeem!(pair, endpoint, token)
    key = pairtoken()
    grant = lock(pair.state) do state
        invite = get(state.invites, endpoint.device, nothing)
        if invite !== nothing && invite.expires > time_ns() && invite.key == pairkey(token)
            delete!(state.invites, endpoint.device)
            state.serial += 1
            value = PairGrant(state.serial, invite.session, endpoint.device, false)
            state.grants[pairkey(key)] = value
        end
    end
    grant === nothing ? nothing : begin
        pair.changed(grant.session)
        key
    end
end

function permit!(pair, session, id, action)
    updated = lock(pair.state) do state
        entries = filter(entry -> last(entry).session === session && last(entry).id == id, state.grants)
        if isempty(entries)
            false
        else
            key, grant = only(entries)
            if action == "revoke"
                delete!(state.grants, key)
            else
                state.grants[key] = PairGrant(grant.id, grant.session, grant.device, action == "allow")
            end
            true
        end
    end
    updated && pair.changed(session)
    updated
end

function connected!(pair, grant, delta)
    changed = lock(pair.state) do state
        before = get(state.connections, grant.id, 0)
        after = before + delta
        iszero(after) ? delete!(state.connections, grant.id) : (state.connections[grant.id] = after)
        iszero(before) != iszero(after)
    end
    changed && pair.changed(grant.session)
    nothing
end

function presence(state::PairState, session)
    sort!([PairPresence(grant.id, pairdevice(grant.device), grant.control, haskey(state.connections, grant.id)) for grant in values(state.grants) if grant.session === session]; by=entry -> entry.id)
end

function pairingview(pair, session)
    lock(pair.state) do state
        valid(device) = get(state.invites, device, nothing)
        available(invite) = invite !== nothing && invite.session === session && invite.expires > time_ns() ? invite : nothing
        PairView(available(valid(PairBrowser)), available(valid(PairPhone)), state.phone, presence(state, session))
    end
end

include("gateway.jl")
