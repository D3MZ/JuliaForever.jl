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

workload(::RuntimeTrace) = "Define reproduce() returning (interface::JuliaForever.Web, request::JuliaForever.HTTP.Request) for the affected route. The harness times JuliaForever.respond(interface, request). Define validate(response) to return a deterministic result without IDs or timestamps."

function measure(trace, ::Val{:slow}, reproduce, validate)
    interface, request = reproduce()
    route = get(split(webpath(request), '/'; keepempty=false), 1, "index")
    started = time_ns()
    response = respond(interface, request)
    duration_ns = time_ns() - started
    (; duration_ns, value=validate(response), eligible=route == trace.operation && 200 <= response.status < 400)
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
    digest = bytes2hex(sha256(JSON.json(result.value)))
    save!("measurement.json", (; result.duration_ns, digest, eligible=result.eligible && !isnothing(result.value)))
end

function measurements(runtime, source, patch, script, payload, settings)
    mktempdir() do root
        apply!(snapshot(source, root), patch)
        write(joinpath(root, "reproduce.jl"), script)
        write(joinpath(root, "trace.json"), payload)
        code = """
        using JuliaForever
        trace = JuliaForever.jsoninput(read("trace.json", String))
        include("reproduce.jl") do expression
            expression == :(reproduce()) ? :(JuliaForever.benchmark(trace, reproduce, @isdefined(validate) ? validate : nothing)) : expression
        end
        """
        file = joinpath(root, "measurement.json")
        map(1:settings.benchmark_samples) do _
            rm(file; force=true)
            runisolated(runtime, root, code, settings.request_seconds)
            jsoninput(read(file, String))
        end
    end
end

function assess(before, after, limit)
    reference = first(after).digest
    if !all(sample -> sample.eligible && sample.duration_ns > limit, before)
        :not_reproduced
    elseif !all(sample -> sample.eligible && sample.digest == reference, after)
        :incorrect_result
    elseif !all(sample -> sample.digest == reference, before)
        :changed_result
    elseif all(sample -> 0 < sample.duration_ns <= limit, after)
        :verified
    else
        :over_budget
    end
end

function verify(runtime, source, work, trace, payload, settings, attempt)
    patch = changes(source, work)
    file = joinpath(work, "reproduce.jl")
    if isempty(patch)
        (; reason=:no_change)
    elseif isfile(file) && !islink(file)
        script = read(file, String)
        before = measurements(runtime, source, (), script, payload, settings)
        after = measurements(runtime, source, patch, script, payload, settings)
        reason = assess(before, after, budget(trace, settings))
        evidence = (; reproducer_sha256=bytes2hex(sha256(script)), before_ns=map(sample -> sample.duration_ns, before),
            after_ns=map(sample -> sample.duration_ns, after), result_sha256=first(after).digest)
        reason === :verified ? VerifiedRepair("Fix " * incidenttitle(trace), patch, attempt, evidence) : (; reason, evidence)
    else
        (; reason=:missing_reproducer)
    end
end
