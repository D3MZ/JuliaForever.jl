using Random: RandomDevice

include("actions.jl")

struct CredentialRequest
    id::UUID
    session::Symbol
    name::String
    purpose::String
    action::KeychainAction
    started::UInt64
end

struct CredentialInput
    choice::Symbol
    account::String
    secret::Vector{UInt8}
    expires::Union{Nothing,Float64}
end

CredentialInput(choice::Symbol) = CredentialInput(choice, "", UInt8[], nothing)
Base.show(io::IO, ::CredentialInput) = print(io, "CredentialInput(••••)")
function wipe!(input::CredentialInput)
    fill!(input.secret, 0x00)
    nothing
end

struct CredentialTicket
    request::CredentialRequest
    answer::Channel{CredentialInput}
end

struct Keychain{V}
    vault::V
    pending::Base.Lockable{Dict{UUID,CredentialTicket},ReentrantLock}
end

backend(::Val) = nothing
include("../../../ext/applekeychain.jl")

Keychain(vault=backend(Val(Sys.KERNEL))) = Keychain(vault, Base.Lockable(Dict{UUID,CredentialTicket}()))
keychainavailable(value) = value isa Keychain && value.vault !== nothing

const KEYCHAIN_SETTINGS = (approval_seconds=300, https_timeout_seconds=30, admin=(;))

function keychaintools()
    kind = (type="string", enum=("basic", "bearer", "form", "sudo"))
    schema = parameters((name=STRINGPROPERTY, purpose=STRINGPROPERTY, kind, target=STRINGPROPERTY, user_field=STRINGPROPERTY, secret_field=STRINGPROPERTY, followup_url=STRINGPROPERTY); required=(:name, :purpose, :kind, :target))
    description = "Ask the user to unlock a credential in the Keychain control, never in chat. Supply a reusable label and purpose. Basic and bearer make one HTTPS GET; form makes one HTTPS POST with user_field and secret_field and optionally one same-origin GET to followup_url using temporary session cookies. Set target to the exact HTTPS URL, or for sudo, a user-configured command alias (no arguments). Returns only status; no browser session or secret is returned. Do not retry after denial."
    (; keychain=ToolSpec(:keychain, description, schema, arguments -> Invocation{:keychain}(:request, arguments)))
end

struct CredentialIntent{K,A}
    keychain::K
    arguments::A
end

(keychain::Keychain)(request) = CredentialIntent(keychain, request.arguments)

pending(::Nothing, session) = CredentialRequest[]
function pending(keychain::Keychain, session)
    lock(keychain.pending) do requests
        sort!([ticket.request for ticket in values(requests) if ticket.request.session === session && !isready(ticket.answer)]; by=request -> request.started)
    end
end

function publicrequest(request::CredentialRequest)
    (; id=string(request.id), request.name, request.purpose, operation=operation(request.action),
       destination=destination(request.action), username=username(request.action))
end

function answer!(keychain, session, id, approval::CredentialInput)
    accepted = lock(keychain.pending) do requests
        ticket = get(requests, id, nothing)
        if ticket !== nothing && ticket.request.session === session && !isready(ticket.answer)
            put!(ticket.answer, approval)
            true
        else
            false
        end
    end
    accepted || wipe!(approval)
    accepted
end

function credentialinput(account, secret::Vector{UInt8}, lifetime, minutes)
    if account isa AbstractString && all(isprint, account) && !isempty(secret)
        lifetime == "once" && return CredentialInput(:once, account, secret, nothing)
        lifetime == "forever" && return CredentialInput(:save, account, secret, nothing)
        if lifetime == "expires" && minutes isa Integer && !(minutes isa Bool) && minutes > 0
            return CredentialInput(:save, account, secret, time() + 60 * Float64(minutes))
        end
    end
    fill!(secret, 0x00)
    nothing
end

function forget(keychain::Keychain, name)
    credentialname(name) ? credentialstatus(Val(forget(keychain.vault, name))) : "Enter a saved credential label."
end
credentialstatus(::Val{:removed}) = "Removed from Keychain."
credentialstatus(::Val{:missing}) = "No saved credential with that label."
credentialstatus(::Val{:exists}) = "That label already exists; forget it before replacing it."
credentialstatus(::Val{:unavailable}) = "macOS Keychain is locked or access was denied."

function redeem(keychain, request, approval, controls, timeout)
    (; action, name) = request
    allowed() = all(signal[] for signal in controls)
    approval.choice === :deny && return (; error="The user denied the credential request.")
    allowed() || return (; error="The run was cancelled.")
    if approval.choice === :saved
        bytes = readsecret(keychain.vault, name)
        bytes isa Symbol && return (; error=credentialstatus(Val(bytes)))
        record = try
            JSON.parse(bytes)
        catch error
            error isa InterruptException && rethrow()
            return (; error="The saved credential is invalid.")
        finally
            fill!(bytes, 0x00)
        end
        record["scope"] == scope(action) || return (; error="The saved credential is bound to a different action or destination.")
        expires = record["expires"]
        expires !== nothing && expires <= time() && return (; error="The saved credential has expired. Forget its label before saving a replacement.")
        allowed() ? usecredential(action, record["account"], record["secret"], timeout) : (; error="The run was cancelled.")
    else
        username(action) && isempty(approval.account) && return (; error="A username is required for this action.")
        secret = String(copy(approval.secret))
        isvalid(secret) || return (; error="The credential must be valid UTF-8.")
        if approval.choice === :save
            bytes = Vector{UInt8}(codeunits(JSON.json((; scope=scope(action), approval.account, secret, approval.expires))))
            status = try
                store(keychain.vault, name, bytes)
            finally
                fill!(bytes, 0x00)
            end
            status === :saved || return (; error=credentialstatus(Val(status)))
        end
        allowed() ? usecredential(action, approval.account, secret, timeout) : (; error="The run was cancelled.")
    end
end

function finish!(keychain, ticket)
    lock(keychain.pending) do requests
        pop!(requests, ticket.request.id, nothing)
        isready(ticket.answer) ? take!(ticket.answer) : nothing
    end
end

Base.@nospecializeinfer function awaitcredential(@nospecialize(run::Run), keychain, ticket, settings)
    approval = nothing
    try
        status = try
            publish(run, run.initial, :keychain, nothing)
            timedwait(() -> isready(ticket.answer) || !all(signal[] for signal in run.control), settings.approval_seconds)
        finally
            approval = finish!(keychain, ticket)
            publish(run, run.initial, :keychain, nothing)
        end
        status === :timed_out ? (; error="The keychain request expired.") :
            approval === nothing ? (; error="The run was cancelled.") :
            redeem(keychain, ticket.request, approval, run.control, settings.https_timeout_seconds)
    catch error
        error isa InterruptException && rethrow()
        (; error="The keychain operation failed.")
    finally
        approval === nothing || wipe!(approval)
    end
end

Base.@nospecializeinfer function realize(@nospecialize(run::Run), intent::CredentialIntent)
    keychainavailable(intent.keychain) || return (; error="macOS Keychain is unavailable.")
    settings = get(run.agent.settings, :keychain, KEYCHAIN_SETTINGS)
    args = intent.arguments
    name, purpose, kind = get(args, :name, nothing), get(args, :purpose, nothing), get(args, :kind, nothing)
    credentialname(name) && purpose isa AbstractString && !isempty(strip(purpose)) && kind isa AbstractString ||
        return (; error="Supply a credential label, purpose and action.")
    kind in ("basic", "bearer", "form", "sudo") || return (; error="Choose basic, bearer, form, or sudo.")
    action = credentialaction(Val(Symbol(kind)), args, settings.admin)
    action === nothing && return (; error="Use an HTTPS destination with valid fields, or a configured sudo alias.")
    request = CredentialRequest(uuid4(RandomDevice()), run.initial.id, name, filter(isprint, purpose), action, time_ns())
    ticket = CredentialTicket(request, Channel{CredentialInput}(1))
    lock(requests -> requests[request.id] = ticket, intent.keychain.pending)
    awaitcredential(run, intent.keychain, ticket, settings)
end
