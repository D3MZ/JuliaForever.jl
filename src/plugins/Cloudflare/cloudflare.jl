@settings CloudflareSettings cloudflare(enabled, executable)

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
    tunnel
end

function tunneloutput(output, publish)
    origin = nothing
    announced = false
    try
        while !announced && !eof(output)
            line = readline(output)
            address = match(r"\|\s+(https://[a-z0-9-]+\.trycloudflare\.com)\s+\|", line)
            address === nothing || (origin = String(only(address.captures)))
            if origin !== nothing && occursin("Registered tunnel connection", line)
                publish(origin, "Cloudflare connected")
                announced = true
            end
        end
        foreach(identity, eachline(output))
    finally
        close(output)
        publish("Cloudflare disconnected")
    end
    (; origin, announced)
end

function (plugin::Cloudflare)(target, publish)
    config = Sys.iswindows() ? "NUL" : "/dev/null"
    command = `$(plugin.executable) tunnel --config $config --no-autoupdate --protocol http2 --grace-period 0s --loglevel info --url $target`
    output = Pipe()
    publish("Cloudflare detected · Setting up…")
    process = run(pipeline(command; stdin=devnull, stdout=output, stderr=output); wait=false)
    close(output.in)
    QuickTunnel(process, Threads.@spawn tunneloutput(output, publish))
end

component(::Type{Cloudflare}, options) = Cloudflare(options.executable)
componentcategory(::Type{Cloudflare}) = "Interfaces"
componenttitle(::Type{Cloudflare}) = "Cloudflare Tunnel"
componentdefault(::Type{Cloudflare}) = false
