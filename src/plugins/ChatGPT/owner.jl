struct AuthOwner{T}
    state::Mailbox{T}
    server::HTTP.WebSockets.Server
    retired::Task
end
const AUTHOWNERS = Base.OncePerProcess{Mailbox{Dict{String,AuthOwner}}}(() -> Mailbox(Dict{String,AuthOwner}()))

function Base.close(owner::AuthOwner)
    try close(owner.state) finally wait(owner.retired) end
    nothing
end

function authaddress(path)
    directory = mkpath(dirname(abspath(path)); mode=0o700)
    path = joinpath(realpath(directory), basename(path))
    secretpath = path * ".owner"
    isfile(secretpath) || try
        writeauthfile(stream -> write(stream, rand(RandomDevice(), UInt8, 32)), secretpath; publish=hardlink)
    catch
        isfile(secretpath) || rethrow()
    end
    secret = read(secretpath)
    length(secret) == 32 || throw(ChatGPTAuthError("Invalid local credential-owner key."))
    (; path, secret, port=16_384 + mod(256 * Int(secret[1]) + Int(secret[2]), 49_152))
end

authproof(secret, nonce, challenge, role) = hmac_sha256(secret, [nonce; challenge; UInt8(role)])
authmatches(first, second) = first isa Vector{UInt8} && length(first) == length(second) && iszero(mapreduce(xor, |, first, second; init=0x00))
authwrite(socket, value) = HTTP.WebSockets.send(socket, JSON.json(value))

function authserve(state, secret, socket, retired)
    isopen(state) || return wait(retired)
    nonce, challenge = HTTP.WebSockets.receive(socket), rand(RandomDevice(), UInt8, 32)
    nonce isa Vector{UInt8} && length(nonce) == 32 || return
    HTTP.WebSockets.send(socket, [challenge; authproof(secret, nonce, challenge, 0)])
    authmatches(HTTP.WebSockets.receive(socket), authproof(secret, nonce, challenge, 1)) || return
    message = jsonsnapshot(JSON.parse(HTTP.WebSockets.receive(socket)))
    request(state) do state
        response = try
            (; value=authcommand(state.path, Val(Symbol(message.operation)), message, state.post))
        catch error
            (; error=error isa ChatGPTAuthError ? error.message : "Credential operation failed ($(nameof(typeof(error)))).")
        end
        authwrite(socket, response)
    end
end

function authstart(address; post=HTTP.post)
    request(AUTHOWNERS()) do owners
        previous = get(owners, address.path, nothing)
        previous !== nothing && isopen(previous.state) && return previous
        previous === nothing || wait(previous.retired)
        state = Mailbox((; address.path, post))
        retirement = Channel{Task}(1)
        server = HTTP.WebSockets.listen!(socket -> authserve(state, address.secret, socket, fetch(retirement)), "127.0.0.1", address.port; read_timeout=60, maxframesize=32_768, maxfragmentation=1, invokelatest=true)
        # Release the listener before rejected handshakes can retry.
        retired = Threads.@spawn try wait(state.owner) finally HTTP.WebSockets.forceclose(server) end
        put!(retirement, retired)
        try HTTP.WebSockets.server_addr(server) catch error
            close(state)
            wait(retired)
            error isa HTTP.ProtocolError && return nothing
            rethrow()
        end
        owner = AuthOwner(state, server, retired)
        owners[address.path] = owner
        atexit(() -> close(owner))
        owner
    end
end

function authconnect(operation, address)
    for attempt in 1:3
        try
            response = HTTP.WebSockets.open("ws://127.0.0.1:$(address.port)/"; redirect=false, proxy=nothing, cookies=false, suppress_close_error=true, connect_timeout=3, read_idle_timeout=60, maxframesize=32_768, maxfragmentation=1) do socket
                nonce = rand(RandomDevice(), UInt8, 32)
                HTTP.WebSockets.send(socket, nonce)
                proof = HTTP.WebSockets.receive(socket)
                proof isa Vector{UInt8} && length(proof) == 64 || throw(ChatGPTAuthError("The local credential port belongs to another service."))
                challenge = proof[1:32]
                authmatches(proof[33:64], authproof(address.secret, nonce, challenge, 0)) || throw(ChatGPTAuthError("The local credential port belongs to another service."))
                HTTP.WebSockets.send(socket, authproof(address.secret, nonce, challenge, 1))
                Some(operation(socket))
            end
            response === nothing || return something(response)
        catch error
            error isa Union{HTTP.ConnectError,HTTP.WebSockets.WebSocketError} || rethrow()
        end
        authstart(address)
    end
    throw(ChatGPTAuthError("Could not connect to the local credential owner."))
end

function authrequest(path, message; post=HTTP.post)
    address = authaddress(path)
    if post !== HTTP.post
        owner = authstart(address)
        owner === nothing && throw(ChatGPTAuthError("A custom credential transport requires an owner in this process."))
        return request(state -> authcommand(state.path, Val(Symbol(message.operation)), message, post), owner.state)
    end
    authconnect(address) do socket
        try
            authwrite(socket, message)
            response = jsonsnapshot(JSON.parse(HTTP.WebSockets.receive(socket)))
            haskey(response, :error) && throw(ChatGPTAuthError(response.error))
            response.value
        catch error
            error isa Union{InterruptException,ChatGPTAuthError} && rethrow()
            throw(ChatGPTAuthError("The credential owner disconnected. The operation was not retried; check sign-in before retrying."))
        end
    end
end
