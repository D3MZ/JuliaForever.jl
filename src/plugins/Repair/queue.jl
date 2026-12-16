digest(value) = bytes2hex(sha256(JSON.json(value)))
readjson(path) = jsoninput(read(path, String))

function enqueue!(service::RepairService, id, data)
    directory = mkpath(joinpath(service.directory, id); mode=0o700)
    file = joinpath(directory, "task.json")
    mkpidlock(file * ".lock"; stale_age=service.settings.request_seconds) do
        isfile(file) || save!(file, data)
    end
    directory
end

struct RepairWorker{A,R,S}
    agent::A
    repository::R
    service::S
    runtime::RepairRuntime
end

struct RepairAttempt{W,T}
    worker::W
    trace::T
    directory::String
    number::Int
end

repairoptions(attempt::RepairAttempt) = attempt.worker.service.settings
artifact(attempt, name) = joinpath(attempt.directory, name)
attemptpath(directory, number) = joinpath(directory, "attempt-$number")

function decision!(attempt, stage, passed, evidence)
    result = (; stage, passed, evidence)
    save!(artifact(attempt, "$stage.json"), result)
    save!(artifact(attempt, "decision.json"), result)
    passed
end

function process!(attempt::RepairAttempt)
    decision = artifact(attempt, "decision.json")
    if !isfile(decision)
        decision!(attempt, :started, true, (; attempt.number))
        mktempdir() do source
            checkout!(attempt, source)
            verify!(attempt, source)
        end
    end
    result = readjson(decision)
    if result.stage == "live" && result.passed
        publish!(attempt)
    elseif result.stage == "dispatch"
        observe!(attempt, result.evidence)
    else
        result.stage == "release" && result.passed
    end
end

function process!(worker::RepairWorker, directory)
    options = worker.service.settings
    mkpidlock(joinpath(directory, "worker.pid"); stale_age=options.poll_seconds) do
        outcome = joinpath(directory, "outcome.json")
        if !isfile(outcome)
            trace = readjson(joinpath(directory, "task.json"))
            attempts = (RepairAttempt(worker, trace, attemptpath(directory, n), n) for n in 1:options.repair_attempts)
            released = any(process!, attempts)
            reports = [readjson(artifact(attempt, "decision.json")) for attempt in attempts if isdir(attempt.directory)]
            publication = released ? last(reports).evidence : escalate!(worker.repository, trace, reports, basename(directory))
            save!(outcome, (; attempts=length(reports), publication, reports))
        end
    end
end

function drain!(worker)
    service = worker.service
    ingest!(service, worker.repository)
    jobs = filter(directory -> isfile(joinpath(directory, "task.json")) && !isfile(joinpath(directory, "outcome.json")), readdir(mkpath(service.directory; mode=0o700); join=true))
    foreach(directory -> process!(worker, directory), sort!(jobs; by=directory -> mtime(joinpath(directory, "task.json"))))
end

function appcommand(::Val{:repair}, arguments::Union{Tuple{},Tuple{AbstractString}})
    agent = appagent()
    options = agent.settings.performance
    repo = RepairRepository(Sys.which("gh"), options.repository, commandoutput)
    worker = RepairWorker(agent, repo, RepairService(options), RepairRuntime(options))
    drain!(worker)
    for _ in Iterators.takewhile(_ -> isempty(arguments), Iterators.repeated(worker))
        sleep(options.poll_seconds)
        drain!(worker)
    end
    0
end
