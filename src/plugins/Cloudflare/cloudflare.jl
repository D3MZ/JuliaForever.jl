@settings CloudflareSettings cloudflare(enabled, executable, resolver, request_timeout_seconds)

struct Cloudflare
    executable::String
    settings::CloudflareSettings
end

function cloudflareplugins(settings, env)
    executable = settings.enabled && haskey(env, "PATH") ? Sys.which(settings.executable) : nothing
    executable === nothing ? (;) : instantiateplugins((BUILTINENTRIES.cloudflare,), (; executable, settings))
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

function request(plugin::Cloudflare, url; options...)
    HTTP.get(url; cookies=false, redirect=false, retry=false, request_timeout=plugin.settings.request_timeout_seconds, options...)
end

function resolve(plugin::Cloudflare, process, origin)
    name = HTTP.URI(origin).host
    resolved = false
    while process_running(process) && !resolved
        response = request(plugin, plugin.settings.resolver; query=(; name), headers=["Accept" => "application/dns-json"])
        records = JSON.parse(response.body)
        resolved = haskey(records, "Answer") && !isempty(records["Answer"])
        if !resolved
            # Let the negative DNS record expire without priming the system resolver's cache.
            ttl = only(records["Authority"])["TTL"]::Int
            timedwait(() -> process_exited(process), ttl)
        end
    end
    resolved && process_running(process)
end

function tunneloutput(plugin, process, output, publish)
    origin = nothing
    announced = false
    try
        while !announced && !eof(output)
            line = readline(output)
            address = match(r"\|\s+(https://[a-z0-9-]+\.trycloudflare\.com)\s+\|", line)
            address === nothing || (origin = String(only(address.captures)))
            if origin !== nothing && occursin("Registered tunnel connection", line)
                announced = resolve(plugin, process, origin)
                if announced
                    publish(origin, "Cloudflare connected") do url
                        request(plugin, "$url/").status == 200 && process_running(process)
                    end
                end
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
    reader = Threads.@spawn tunneloutput(plugin, process, output, publish)
    QuickTunnel(process, errormonitor(reader))
end

component(::Type{Cloudflare}, options) = Cloudflare(options.executable, options.settings)
componentcategory(::Type{Cloudflare}) = "Interfaces"
componenttitle(::Type{Cloudflare}) = "Cloudflare Tunnel"
componentdefault(::Type{Cloudflare}) = false
