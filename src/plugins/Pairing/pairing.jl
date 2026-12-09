@kwdef struct PairingSettings
    enabled::Bool = true
    invite_seconds::Int = 180
    presence_seconds::Int = 75
    connect_seconds::Int = 5
    bind::String = ""
    host::String = ""
    port::Int = 8443
    certificate::String = ""
    trust_certificate::String = ""
    haproxy::String = "haproxy"
    qrencode::String = "qrencode"
end

@enum PairDevice PairBrowser PairPhone

struct PairEndpoint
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
    status::String
    endpoint::Union{Nothing,PairEndpoint}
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

Pairing(settings, changed) = Pairing(settings, Base.Lockable(PairState("", nothing, Dict(), Dict(), Dict(), 0, 0, nothing, nothing)), changed)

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

function pairendpoint!(pair, authority, gateway)
    endpoint = PairEndpoint(authority, "https://$authority", "__Host-jf-" * pairtoken(), gateway)
    lock(state -> state.endpoint = endpoint, pair.state)
    nothing
end

function unpair!(pair, session, status)
    lock(pair.state) do state
        state.status = status
        state.endpoint = nothing
        empty!(state.invites)
        empty!(state.grants)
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

function PairInvite(device, endpoint::PairEndpoint, session, settings)
    token = pairtoken()
    url = "$(endpoint.origin)/#pair=$token"
    qr = device === PairPhone ? pairqr(settings.qrencode, url) : String[]
    PairInvite(session, pairkey(token), time_ns() + UInt64(settings.invite_seconds) * 1_000_000_000, url, qr)
end

function phoneinvite(endpoint, session, settings)
    try
        PairInvite(PairPhone, endpoint, session, settings)
    catch error
        error isa InterruptException && rethrow()
        nothing
    end
end

function invite!(pair, session)
    generation, endpoint = lock(pair.state) do state
        state.generation += 1
        empty!(state.invites)
        state.generation, state.endpoint
    end
    invite!(pair, session, generation, endpoint)
end

invite!(pair, session, generation, ::Nothing) = nothing
function invite!(pair, session, generation, endpoint::PairEndpoint)
    phone = phoneinvite(endpoint, session, pair.settings)
    browser = PairInvite(PairBrowser, endpoint, session, pair.settings)
    lock(pair.state) do state
        if state.generation == generation && state.endpoint === endpoint
            state.status = phone === nothing ? "Phone QR unavailable · check qrencode" : ""
            state.invites[PairBrowser] = browser
            phone === nothing || (state.invites[PairPhone] = phone)
            state.expiry === nothing || close(state.expiry)
            state.expiry = Timer(_ -> pair.changed(session), pair.settings.invite_seconds)
        end
    end
    pair.changed(session)
    nothing
end

function redeem!(pair, endpoint, token)
    key, digest = pairtoken(), pairkey(token)
    grant = lock(pair.state) do state
        if state.endpoint === endpoint
            now = time_ns()
            for (device, invite) in state.invites
                if invite.expires > now && invite.key == digest
                    delete!(state.invites, device)
                    state.serial += 1
                    value = PairGrant(state.serial, invite.session, device, false)
                    state.grants[pairkey(key)] = value
                    return value
                end
            end
        end
        nothing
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
        PairView(available(valid(PairBrowser)), available(valid(PairPhone)), state.status, presence(state, session))
    end
end

include("gateway.jl")
