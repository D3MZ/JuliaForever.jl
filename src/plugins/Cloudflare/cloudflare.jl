@kwdef struct CloudflareSettings
    enabled::Bool = DEFAULTS.cloudflare.enabled
    executable::String = DEFAULTS.cloudflare.executable
end

struct Cloudflare
    executable::String
end

function cloudflareplugins(settings, env)
    executable = settings.enabled && haskey(env, "PATH") ? Sys.which(settings.executable) : nothing
    executable === nothing ? (;) : instantiateplugins((BUILTINENTRIES.cloudflare,), (; executable))
end

struct QuickTunnel
    process::Base.Process
    reader::Task
end

function Base.close(tunnel::QuickTunnel)
    process_running(tunnel.process) && kill(tunnel.process)
    wait(tunnel.process)
    wait(tunnel.reader)
    nothing
end

function tunneloutput(output, publish)
    origin = nothing
    announced = false
    try
        for line in eachline(output)
            announced && continue
            address = match(r"\|\s+(https://[a-z0-9-]+\.trycloudflare\.com)\s+\|", line)
            address === nothing || (origin = String(only(address.captures)))
            if origin !== nothing && occursin("Registered tunnel connection", line)
                publish(origin, "Cloudflare connected")
                announced = true
            end
        end
    finally
        close(output)
        publish(nothing, announced ? "Cloudflare disconnected" : "Cloudflare unavailable")
    end
    nothing
end

function (plugin::Cloudflare)(target, publish)
    publish(nothing, "Cloudflare detected")
    config = Sys.iswindows() ? "NUL" : "/dev/null"
    command = `$(plugin.executable) tunnel --config $config --no-autoupdate --protocol http2 --grace-period 0s --loglevel info --url $target`
    output = Pipe()
    publish(nothing, "Cloudflare detected · Setting up…")
    try
        process = run(pipeline(ignorestatus(command); stdin=devnull, stdout=output, stderr=output); wait=false)
        close(output.in)
        QuickTunnel(process, Threads.@spawn tunneloutput(output, publish))
    catch error
        close(output)
        error isa Union{Base.IOError,SystemError} || rethrow()
        publish(nothing, "Cloudflare unavailable")
        nothing
    end
end

builtin!(:cloudflare, options -> Cloudflare(options.executable); name="Cloudflare Tunnel", description="Publish a private HTTPS sign-in link for this web interface.", category="Interfaces", isdefault=false)
