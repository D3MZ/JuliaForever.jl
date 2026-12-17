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
    for file in ("probe.jl", "observe.jl")
        cp(joinpath(buildsource(), "src", "plugins", "Repair", file), joinpath(root, file))
    end
    cp(artifact(attempt, "reproduce.jl"), joinpath(root, "reproduce.jl"))
    save!(joinpath(root, "trace.json"), attempt.trace)
end

function measurements(attempt, source, patch, stage)
    code = """
        using JuliaForever
        include("probe.jl")
        include("reproduce.jl")
        Probe.benchmark(JuliaForever.readjson("trace.json"), reproduce, @isdefined(validate) ? validate : nothing)
    """
    prepare = Fix1(preparetrial, attempt)
    [trial(attempt, source, patch, "$stage-$n", code; prepare) for n in 1:repairoptions(attempt).benchmark_samples]
end

function eligible(trace, sample)
    !isnothing(sample.result) && sample.result.eligible &&
        (trace.trigger != "slow" || webarea(Symbol(sample.result.route)) === Symbol(trace.operation))
end

function reproduces(attempt, stage, (index, sample))
    trace = attempt.trace
    # The original exception must escape. Upstream can instead return an explicitly wrong result.
    if trace.trigger == "failure" && (stage === :before || isnothing(sample.result))
        log = read(artifact(attempt, "$stage-$index.log"), String)
        !iszero(sample.exitcode) && occursin(trace.exception, log) && occursin(first(trace.stack), log)
    elseif isnothing(trace.limit_ns)
        eligible(trace, sample) && sample.result.digest == digest(false)
    else
        eligible(trace, sample) && sample.result.duration_ns > trace.limit_ns
    end
end

function reproduced(attempt, stage, samples)
    !isempty(samples) && all(pair -> reproduces(attempt, stage, pair), enumerate(samples))
end

function baseline!(attempt, source)
    samples = measurements(attempt, source, (), :before)
    sha = bytes2hex(sha256(read(artifact(attempt, "reproduce.jl"))))
    passed = reproduced(attempt, :before, samples)
    decision!(attempt, :baseline, passed, (; sha, samples))
end

function replay(baseline, after, trace)
    limit = trace.limit_ns
    expected = isnothing(limit) ? digest(true) : first(baseline.samples).result.digest
    stable = isnothing(limit) || all(sample -> sample.result.digest == expected, baseline.samples)
    passed = stable && !isempty(after) && all(after) do sample
        eligible(trace, sample) && sample.result.digest == expected && (isnothing(limit) || 0 < sample.result.duration_ns <= limit)
    end
    passed, (; baseline, after, expected, limit)
end

function replay!(attempt, source)
    baseline = readjson(artifact(attempt, "baseline.json")).evidence
    after = measurements(attempt, source, candidate(attempt), :after)
    decision!(attempt, :replay, replay(baseline, after, attempt.trace)...)
end

function persists!(attempt, upstream)
    baseline = readjson(artifact(attempt, "baseline.json")).evidence
    samples = measurements(attempt, upstream.path, (), :upstream)
    persists = reproduced(attempt, :upstream, samples)
    correct, evidence = replay(baseline, samples, attempt.trace)
    decision!(attempt, :upstream, persists || correct, (; persists, correct, evidence...))
    correct && resolve!(attempt, upstream)
    persists
end

function resolve!(attempt::RepairAttempt, upstream)
    base = readjson(artifact(attempt, "base.json"))
    # A public report can be resolved at its own revision without recommending an installation change.
    applicable = base.origin in upstream.commits && (haskey(attempt.trace, :number) || base.relation in ("upstream_ahead", "same"))
    if applicable
        passed, live = exercise(attempt, upstream.path, ())
        if passed
            url = "https://github.com/$(attempt.worker.repository.slug)/commit/$(upstream.id)"
            route = base.origin == base.installed && base.relation == "upstream_ahead" ? :upstream : :resolved
            decision!(attempt, :resolved, true, (; route, revision=upstream.id, html_url=url, base, live))
        else
            decision!(attempt, :live, false, live)
        end
    else
        decision!(attempt, :local, false, (; route=:local, base))
    end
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

function exercise(attempt, source, patch, name="live")
    options = repairoptions(attempt)
    code = """
        using JuliaForever
        include("probe.jl")
        include("reproduce.jl")
        mktempdir() do root
            Probe.observeapp(root, $(options.benchmark_samples)) do host, url, samples
                JuliaForever.save!("measurement.json", (; samples, verified=verify(host, url)))
            end
        end
    """
    live = trial(attempt, source, patch, name, code; prepare=Fix1(preparetrial, attempt))
    passed = !isnothing(live.result) && live.result.verified === true &&
        length(live.result.samples) == options.benchmark_samples && healthy(live.result.samples, options)
    passed, live
end

live!(attempt, source) = decision!(attempt, :live, exercise(attempt, source, candidate(attempt))...)
