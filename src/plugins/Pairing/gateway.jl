const PAIR_GROUP = "X25519MLKEM768"

function isprivatebind(address)
    occursin(r"\A(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}\z", address) || return false
    parts = map(part -> tryparse(UInt8, part), split(address, '.'))
    any(isnothing, parts) && return false
    a, b = parts
    address == "127.0.0.1" || a == 10 || (a == 172 && 16 <= b <= 31) || (a == 192 && b == 168)
end

ispairedauthority(host) = ncodeunits(host) <= 253 && all(label -> occursin(r"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z", label), split(host, '.'))

function gatewayconfig(settings, authority, key, backend)
    """
    global
        tune.ssl.cachesize 0
    defaults
        mode http
        timeout connect $(settings.connect_seconds)s
        timeout client $(settings.presence_seconds)s
        timeout server $(settings.presence_seconds)s
        timeout tunnel $(settings.presence_seconds)s
    frontend pair
        bind $(settings.bind):$(settings.port) ssl crt certificate.pem ssl-min-ver TLSv1.3 ssl-max-ver TLSv1.3 curves $PAIR_GROUP no-tls-tickets
        http-request deny unless { hdr(host) -i $authority } { ssl_fc_curve -i $PAIR_GROUP }
        http-request set-header X-JF-Gateway $key
        default_backend julia
    backend julia
        server jf 127.0.0.1:$backend
    """
end

struct PairGateway
    process::Base.Process
    directory::String
end

function Base.close(gateway::PairGateway)
    process_running(gateway.process) && kill(gateway.process)
    wait(gateway.process)
    rm(gateway.directory; recursive=true, force=true)
    nothing
end

function pairgateway(pair, session, backend)
    settings = pair.settings
    isempty(settings.bind) && return nothing
    host = lowercase(isempty(settings.host) ? settings.bind : settings.host)
    authority = settings.port == 443 ? host : "$host:$(settings.port)"
    if !isprivatebind(settings.bind) || !ispairedauthority(host) || !(1 <= settings.port <= 65535) || !isfile(settings.certificate)
        phoneerror!(pair, session, "Phone: set a private bind address and a trusted PEM in [pairing].")
        return nothing
    elseif Sys.which(settings.haproxy) === nothing || Sys.which(settings.qrencode) === nothing
        phoneerror!(pair, session, "Phone: install HAProxy (OpenSSL 3.5+) and qrencode.")
        return nothing
    end
    key = pairtoken()
    directory = mktempdir()
    try
        symlink(abspath(settings.certificate), joinpath(directory, "certificate.pem"))
        write(joinpath(directory, "pair.cfg"), gatewayconfig(settings, authority, key, backend))
        command = `$(settings.haproxy) -C $directory -f pair.cfg`
        if success(pipeline(`$command -c`; stdin=devnull, stdout=devnull, stderr=devnull))
            process = run(pipeline(ignorestatus(`$command -db`); stdin=devnull, stdout=devnull, stderr=devnull); wait=false)
            pairendpoint!(pair, PairPhone, authority, key)
            return PairGateway(process, directory)
        end
    catch error
        error isa InterruptException && rethrow()
    end
    rm(directory; recursive=true, force=true)
    phoneerror!(pair, session, "Phone: HAProxy could not start $PAIR_GROUP TLS.")
    nothing
end
