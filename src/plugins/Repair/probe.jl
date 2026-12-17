# Use one verifier across both snapshots, including revisions predating the repair worker.
module Probe

using JuliaForever: DEFAULTS, HTTP, JSON, UserMessage, FinalResponse, apphost, baseplugins, digest, hoststate,
    phase, replaychat, respond, save!, serveweb, stopweb, submit, uuid4, webpath, weburl

include("observe.jl")

function measure(trace, ::Union{Val{:failure},Val{:issue}}, reproduce, validate)
    started = time_ns()
    value = reproduce()
    (; duration_ns=time_ns() - started, value, eligible=value isa Bool)
end

function measure(trace, ::Val{:slow}, reproduce, validate)
    interface, request = reproduce()
    route = Symbol(get(split(webpath(request), '/'; keepempty=false), 1, "index"))
    started = time_ns()
    response = respond(interface, request)
    duration_ns = time_ns() - started
    (; duration_ns, value=validate(response), route, eligible=200 <= response.status < 400)
end

function measure(trace, ::Union{Val{:stall},Val{:sustained}}, reproduce, validate)
    frames, value = reproduce()
    times = [frametime(frame, Val(Symbol(trace.stage))) for frame in frames if string(phase(frame.phase)) == trace.phase]
    (; duration_ns=maximum(times), value, eligible=true)
end

frametime(frame, ::Val{:prepare}) = frame.prepare
frametime(frame, ::Val{:draw}) = frame.view
frametime(frame, ::Val{:output}) = frame.output
frametime(frame, ::Val{:post}) = frame.previous_finish
frametime(frame, ::Val{:schedule}) = max(frame.interval, frame.input)

function benchmark(trace, reproduce, validate)
    result = measure(trace, Val(Symbol(trace.trigger)), reproduce, validate)
    save!("measurement.json", (; result.duration_ns, digest=digest(result.value), eligible=result.eligible && !isnothing(result.value), route=get(result, :route, nothing)))
end

end
