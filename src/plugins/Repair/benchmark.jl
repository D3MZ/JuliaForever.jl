struct VerifiedRepair{E}
    title::String
    changes::Vector{SourceChange}
    attempts::Int
    evidence::E
end

struct Exhausted
    attempts::Int
    evidence::Vector{Symbol}
end

function workload(trace::RuntimeTrace)
    trace.trigger === :failure ? "Define reproduce() to exercise the exact failing call. Let the original exception escape; assert correctness after the fix and return a deterministic result." :
        "Define reproduce() returning (interface::JuliaForever.Web, request::JuliaForever.HTTP.Request) for the affected route. The harness times JuliaForever.respond(interface, request). Define validate(response) to assert correctness and return a deterministic result without IDs or timestamps."
end

function measure(trace, ::Val{:failure}, reproduce, validate)
    started = time_ns()
    try
        value = reproduce()
        (; duration_ns=time_ns() - started, value, error="", stack=())
    catch error
        error isa InterruptException && rethrow()
        frames = stacktrace(catch_backtrace())
        stack = filter(!isnothing, map(sourcelocation, frames))
        (; duration_ns=time_ns() - started, value=nothing, error=exceptionname(error), stack)
    end
end

function measure(trace, ::Val{:slow}, reproduce, validate)
    interface, request = reproduce()
    route = get(split(webpath(request), '/'; keepempty=false), 1, "index")
    route == trace.operation || error("Expected route $(trace.operation), got $route")
    started = time_ns()
    response = respond(interface, request)
    duration_ns = time_ns() - started
    200 <= response.status < 400 || error("HTTP $(response.status)")
    (; duration_ns, value=validate(response), error="", stack=())
end

function measure(trace, ::Union{Val{:stall},Val{:sustained}}, reproduce, validate)
    frames, value = reproduce()
    extension = Base.get_extension(@__MODULE__, :JuliaForeverTachikomaExt)
    times = [frametime(frame, Val(Symbol(trace.stage))) for frame in frames if string(extension.phase(frame.phase)) == trace.phase]
    (; duration_ns=maximum(times), value, error="", stack=())
end

frametime(frame, ::Val{:prepare}) = frame.prepare
frametime(frame, ::Val{:draw}) = frame.view
frametime(frame, ::Val{:output}) = frame.output
frametime(frame, ::Val{:post}) = frame.previous_finish
frametime(frame, ::Val{:schedule}) = max(frame.interval, frame.input)

function benchmark(trace, reproduce, validate)
    result = measure(trace, Val(Symbol(trace.trigger)), reproduce, validate)
    isempty(result.error) && result.value === nothing && error("Missing correctness result.")
    digest = bytes2hex(sha256(JSON.json(result.value)))
    save!("measurement.json", (; result.duration_ns, result.error, result.stack, digest))
end

function measurements(runtime, source, patch, script, payload, settings)
    mktempdir() do root
        apply!(snapshot(source, root), patch)
        write(joinpath(root, "reproduce.jl"), script)
        write(joinpath(root, "trace.json"), payload)
        code = """
        using JuliaForever
        realpath(pkgdir(JuliaForever)) == realpath(pwd()) || error("Expected the isolated Julia Forever source.")
        trace = JuliaForever.jsoninput(read("trace.json", String))
        include("reproduce.jl") do expression
            expression == :(reproduce()) ? :(JuliaForever.benchmark(trace, reproduce, @isdefined(validate) ? validate : nothing)) : expression
        end
        isfile("measurement.json") || error("End reproduce.jl with a standalone reproduce() call.")
        """
        file = joinpath(root, "measurement.json")
        map(1:settings.benchmark_samples) do _
            rm(file; force=true)
            runisolated(runtime, root, code, settings.request_seconds)
            jsoninput(read(file, String))
        end
    end
end

function reproduces(trace, before, limit)
    all(sample -> isempty(sample.error) && sample.duration_ns > limit, before)
end

function reproduces(trace::RuntimeTrace, before, limit)
    if trace.trigger === :failure
        all(sample -> sample.error == trace.error && !isempty(sample.stack) && (isempty(trace.stack) || first(trace.stack) in sample.stack), before)
    else
        all(sample -> isempty(sample.error) && sample.duration_ns > limit, before)
    end
end

function verify(runtime, source, work, trace, payload, settings, attempt)
    patch = changes(source, work)
    isempty(patch) && return (; reason=:no_change)
    file = joinpath(work, "reproduce.jl")
    isfile(file) && !islink(file) || return (; reason=:missing_reproducer)
    script = read(file, String)
    limit = budget(trace, settings)
    before = measurements(runtime, source, (), script, payload, settings)
    reproduces(trace, before, limit) || return (; reason=:not_reproduced, before)
    after = measurements(runtime, source, patch, script, payload, settings)
    stable = all(sample -> isempty(sample.error) && sample.digest == first(after).digest, after)
    stable || return (; reason=:incorrect_result, before, after)
    if trace.trigger !== :failure
        matches = all(sample -> sample.digest == first(after).digest, before)
        matches || return (; reason=:changed_result, before, after)
        all(sample -> 0 < sample.duration_ns <= limit, after) || return (; reason=:over_budget, before, after)
    end
    evidence = (; reproducer_sha256=bytes2hex(sha256(script)), before_ns=map(sample -> sample.duration_ns, before),
        after_ns=map(sample -> sample.duration_ns, after), baseline_error=first(before).error, result_sha256=first(after).digest)
    VerifiedRepair("Fix " * incidenttitle(trace), patch, attempt, evidence)
end
