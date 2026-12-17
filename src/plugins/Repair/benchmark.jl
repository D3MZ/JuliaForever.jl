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
    (; duration_ns, value=validate(response), eligible=webarea(route) === Symbol(trace.operation) && 200 <= response.status < 400)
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
    save!("measurement.json", (; result.duration_ns, digest=digest(result.value), eligible=result.eligible && !isnothing(result.value)))
end

function trial(attempt, source, patch, name, code; credentials=Dict{String,String}(), prepare=identity)
    settings = repairoptions(attempt)
    mktempdir() do root
        apply!(snapshot(source, root), patch)
        prepare(root)
        log = artifact(attempt, "$name.log")
        process = runisolated(attempt.worker.runtime, root, code, settings.repair_seconds, log; credentials)
        file = joinpath(root, "measurement.json")
        measured = success(process) && isfile(file) && !islink(file)
        output = measured ? "" : prefixbytes(read(log, String), settings.diagnosis_bytes)
        (; process.exitcode, process.termsignal, output, result=measured ? readjson(file) : nothing)
    end
end

function preparetrial(attempt, root)
    cp(artifact(attempt, "reproduce.jl"), joinpath(root, "reproduce.jl"))
    save!(joinpath(root, "trace.json"), attempt.trace)
end

function measurements(attempt, source, patch, stage)
    code = """
        using JuliaForever
        include("reproduce.jl")
        JuliaForever.benchmark(JuliaForever.readjson("trace.json"), reproduce, @isdefined(validate) ? validate : nothing)
    """
    prepare = Fix1(preparetrial, attempt)
    [trial(attempt, source, patch, "$stage-$n", code; prepare) for n in 1:repairoptions(attempt).benchmark_samples]
end

eligible(sample) = sample.result !== nothing && sample.result.eligible
function reproduces(attempt, (index, sample))
    trace = attempt.trace
    if trace.trigger == "failure"
        log = read(artifact(attempt, "before-$index.log"), String)
        !iszero(sample.exitcode) && occursin(trace.exception, log) && occursin(first(trace.stack), log)
    elseif trace.trigger == "issue"
        eligible(sample) && sample.result.digest == digest(false)
    else
        eligible(sample) && sample.result.duration_ns > trace.limit_ns
    end
end

function baseline!(attempt, source)
    samples = measurements(attempt, source, (), :before)
    sha = bytes2hex(sha256(read(artifact(attempt, "reproduce.jl"))))
    passed = !isempty(samples) && all(Fix1(reproduces, attempt), enumerate(samples))
    decision!(attempt, :baseline, passed, (; sha, samples))
end

function replay!(attempt, source)
    baseline = readjson(artifact(attempt, "baseline.json")).evidence
    after = measurements(attempt, source, candidate(attempt), :after)
    limit = attempt.trace.limit_ns
    expected = isnothing(limit) ? digest(true) : first(baseline.samples).result.digest
    stable = isnothing(limit) || all(sample -> sample.result.digest == expected, baseline.samples)
    passed = stable && all(after) do sample
        eligible(sample) && sample.result.digest == expected && (isnothing(limit) || 0 < sample.result.duration_ns <= limit)
    end
    decision!(attempt, :replay, passed, (; baseline, after, expected, limit))
end

function benchmarks!(attempt, source)
    options = repairoptions(attempt)
    code = """
        include("refactor.jl")
        results = mktempdir(root -> benchmark(root, $(options.benchmark_trials)))
        JuliaForever.save!("measurement.json", [(; row.name, row.nanoseconds, row.bytes) for row in results])
    """
    prepare = root -> cp(joinpath(source, "scripts", "benchmark", "refactor.jl"), joinpath(root, "refactor.jl"))
    # Pair isolated runs under the same machine load.
    reference = Threads.@spawn trial(attempt, source, (), "reference", code; prepare)
    after = trial(attempt, source, candidate(attempt), "candidate", code; prepare)
    before = fetch(reference)
    factor = 1 + options.benchmark_regression_percent // 100
    passed = !isnothing(before.result) && !isnothing(after.result) && !isempty(before.result) &&
        length(before.result) == length(after.result) && all(zip(before.result, after.result)) do (a, b)
            a.name == b.name && 0 < b.nanoseconds <= a.nanoseconds * factor && 0 <= b.bytes <= a.bytes * factor
        end
    decision!(attempt, :benchmarks, passed, (; before, after, options.benchmark_trials, options.benchmark_regression_percent))
end

function live!(attempt, source)
    options = repairoptions(attempt)
    code = """
        using JuliaForever
        include("reproduce.jl")
        mktempdir() do root
            JuliaForever.observeapp(root, $(options.benchmark_samples)) do host, url, samples
                JuliaForever.save!("measurement.json", (; samples, verified=verify(host, url)))
            end
        end
    """
    live = trial(attempt, source, candidate(attempt), "live", code; prepare=Fix1(preparetrial, attempt))
    passed = !isnothing(live.result) && live.result.verified === true &&
        length(live.result.samples) == options.benchmark_samples && healthy(live.result.samples, options)
    decision!(attempt, :live, passed, live)
end
