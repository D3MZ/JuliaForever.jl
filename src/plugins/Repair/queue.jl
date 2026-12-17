using FileWatching.Pidfile: trymkpidlock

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

function incidents(service::RepairService)
    directories = readdir(mkpath(service.directory; mode=0o700); join=true)
    sort!(filter!(dir -> isfile(joinpath(dir, "task.json")), directories); by=dir -> mtime(joinpath(dir, "task.json")))
end

struct RepairJob
    directory::String
    key::String
    failure::Bool
end

function RepairJob(directory)
    trace = JSON.parsefile(joinpath(directory, "task.json"))
    failure = trace.trigger == "failure"
    key = failure ? incidentid(trace.revision, site(trace)) : basename(directory)
    RepairJob(directory, key, failure)
end

# Previously captured variants and imported reports have independent directories.
jobs(service::RepairService) = unique!(job -> job.key, RepairJob.(incidents(service)))

function pending(service::RepairService)
    queued = filter!(job -> !isfile(joinpath(job.directory, "outcome.json")), jobs(service))
    [job.directory for job in sort!(queued; by=job -> !job.failure)]
end

struct RepairLaunch
    preferences::String
    home::String
end

repaircommand(::Nothing) = `$(Base.julia_cmd()) --startup-file=no --project=$(packagepath()) -m JuliaForever repair --once`
repaircommand(binary) = `$binary repair --once`

# Serialize wakeups across windows. The detached worker outlives the UI.
function (launch::RepairLaunch)(service)
    errormonitor(Threads.@spawn begin
        directory = service.directory
        mkpidlock(joinpath(directory, "launch.pid"); stale_age=service.settings.poll_seconds) do
            if !isempty(pending(service))
                command = addenv(repaircommand(appbinary()), "JF_CONFIG" => launch.preferences, "XDG_STATE_HOME" => launch.home, "JF_REPAIR" => "1")
                open(joinpath(directory, "worker.log"), "a") do log
                    wait(shellexec(Cmd(command; dir=directory, detach=true), log))
                end
            end
        end
    end)
end

function appservice(settings, path, env)
    launch = settings.background_repair && path !== nothing ? RepairLaunch(abspath(path), abspath(statehome(env))) : identity
    service = RepairService(settings; env, launch)
    isdir(service.directory) && launch(service)
    service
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
    isfile(decision) || decision!(attempt, :started, true, (; attempt.number))
    if readjson(decision).stage == "started"
        mktempdir() do root
            original, upstream = checkout!(attempt, root)
            verify!(attempt, original, upstream)
        end
    end
    result = readjson(decision)
    if result.stage == "live" && result.passed
        publish!(attempt)
    elseif result.stage == "dispatch"
        observe!(attempt, result.evidence)
    else
        result.stage == "local" || result.stage in ("resolved", "release", "pull", "report") && result.passed
    end
end

attemptcount(directory) = count(startswith("attempt-"), readdir(directory))

function process!(worker::RepairWorker, directory)
    options = worker.service.settings
    trymkpidlock(joinpath(directory, "worker.pid"); stale_age=options.poll_seconds) do
        outcome = joinpath(directory, "outcome.json")
        if !isfile(outcome)
            trace = readjson(joinpath(directory, "task.json"))
            limit = min(attemptcount(directory) + 1, options.repair_attempts)
            attempts = (RepairAttempt(worker, trace, attemptpath(directory, n), n) for n in 1:limit)
            finished = any(process!, attempts)
            if finished || limit == options.repair_attempts
                reports = [readjson(artifact(attempt, "decision.json")) for attempt in attempts if isdir(attempt.directory)]
                publication = finished ? last(reports).evidence : escalate!(worker.repository, trace, reports, basename(directory))
                save!(outcome, (; attempts=length(reports), publication, reports))
            end
        end
        true
    end
end

function drain!(worker)
    service = worker.service
    ingest!(service, worker.repository)
    # Each free slot takes the first unlocked job, reconsidering priority between attempts.
    @sync for _ in 1:service.settings.repair_concurrency
        Threads.@spawn while any(Fix1(process!, worker), pending(service))
        end
    end
end

repairstatus(job::RepairJob) = repairstatus(job.directory)
function repairstatus(directory)
    trace = readjson(joinpath(directory, "task.json"))
    outcome = joinpath(directory, "outcome.json")
    attempts = attemptcount(directory)
    file = joinpath(attemptpath(directory, attempts), "decision.json")
    stage = isfile(file) ? readjson(file).stage : "queued"
    publication = isfile(outcome) ? readjson(outcome).publication : nothing
    evidence = haskey(trace, :log) ? (; trace.detail, trace.request, log=joinpath(directory, trace.log)) : (;)
    (; trace.title, revision=get(trace, :revision, basename(directory)), attempts, stage, publication, directory, evidence...)
end

function repairline(row)
    status = isnothing(row.publication) ? row.stage : string(row.publication.route)
    url = isnothing(row.publication) ? "" : get(row.publication, :html_url, "")
    join(filter(!isempty, (uppercasefirst(status), first(row.revision, 8), sanitize(row.title), url)), " · ")
end

repairs(::Nothing) = "Disabled"
function repairs(service::RepairService)
    history = jobs(service)
    isempty(history) ? "No repairs." : join((repairline(repairstatus(job)) for job in Iterators.reverse(history)), '\n')
end

dispatchcommand(host, selected, ::Val{:repairs}, argument) = repairs(host.repair)

function appcommand(::Val{:repair}, arguments::Union{Tuple{},Tuple{AbstractString}})
    agent = appagent()
    service = RepairService(agent.settings.performance)
    mode = isempty(arguments) ? :watch : Symbol(only(arguments))
    repair!(service, agent, Val(mode))
end

function repair!(service::RepairService, agent, ::Val{Symbol("--status")})
    appprint(JSON.json(map(repairstatus, jobs(service))))
end

function repair!(service::RepairService, agent, mode::Union{Val{:watch},Val{Symbol("--once")}})
    options = service.settings
    repo = RepairRepository(Sys.which("gh"), options.repository, commandoutput)
    worker = RepairWorker(agent, repo, service, RepairRuntime(options))
    drain!(worker)
    for _ in Iterators.takewhile(_ -> mode === Val(:watch), Iterators.repeated(worker))
        sleep(options.poll_seconds)
        drain!(worker)
    end
    0
end
