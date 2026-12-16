struct RepairRepository{F}
    gh::String
    slug::String
    run::F
end

commandoutput(command) = read(command, String)

function buildrevision()
    if isnothing(appbinary())
        root = packagepath()
        if ispath(joinpath(root, ".git"))
            head = readchomp(`git -C $root rev-parse HEAD`)
            dirty = commandoutput(`git -C $root status --porcelain -- src Project.toml ext`)
            isempty(dirty) ? head : "$head-dirty"
        else
            string(Base.pkgversion(@__MODULE__))
        end
    else
        basename(dirname(Sys.BINDIR))
    end
end

function api(repo::RepairRepository, method, path; body=nothing)
    command = `$(repo.gh) api --hostname github.com -H 'X-GitHub-Api-Version: 2026-03-10' --method $method repos/$(repo.slug)$path`
    response = if body === nothing
        repo.run(command)
    else
        mktemp() do file, stream
            JSON.print(stream, body)
            close(stream)
            repo.run(`$command --input $file`)
        end
    end
    jsoninput(response)
end

function ingest!(service, repo)
    label = HTTP.escapeuri(service.settings.issue_label)
    url = "repos/$(repo.slug)/issues?state=open&labels=$label"
    pages = jsoninput(repo.run(`$(repo.gh) api --hostname github.com --paginate --slurp $url`))
    for issue in Iterators.flatten(pages)
        if !haskey(issue, :pull_request)
            trace = (; component=:github, trigger=:issue, limit_ns=nothing, issue.number, issue.title, issue.body, issue.html_url)
            enqueue!(service, "issue-$(issue.number)", trace)
        end
    end
end

function checkout!(attempt, source)
    repo = attempt.worker.repository
    repo.run(`$(repo.gh) repo clone github.com/$(repo.slug) $source -- --depth=1`)
    revision = readchomp(`git -C $source rev-parse HEAD`)
    base = readchomp(`git -C $source branch --show-current`)
    save!(artifact(attempt, "base.json"), (; revision, base))
    run(`$(attempt.worker.runtime.julia) --startup-file=no --project=$source -e 'using Pkg; Pkg.instantiate()'`)
end

function commit!(repo, attempt, revision, title)
    file = artifact(attempt, "commit.json")
    if !isfile(file)
        parent = api(repo, "GET", "/git/commits/$revision")
        entries = [(; change.path, mode="100644", type="blob", change.content) for change in candidate(attempt)]
        tree = api(repo, "POST", "/git/trees"; body=(; base_tree=parent.tree.sha, tree=entries))
        commit = api(repo, "POST", "/git/commits"; body=(; message=title, tree=tree.sha, parents=[revision]))
        save!(file, (; commit.sha))
    end
    readjson(file).sha
end

function openrepair(repo, attempt, base, revision)
    trace = attempt.trace
    title = "Fix " * trace.title
    sha = commit!(repo, attempt, revision, title)
    head = "jf/repair-$sha"
    refs = api(repo, "GET", "/git/matching-refs/heads/$head")
    isempty(refs) && api(repo, "POST", "/git/refs"; body=(ref="refs/heads/$head", sha=sha))
    owner = first(split(repo.slug, '/'))
    pulls = api(repo, "GET", "/pulls?state=all&head=$owner:$head")
    pull = if isempty(pulls)
        hash = readjson(artifact(attempt, "baseline.json")).evidence.sha
        issue = haskey(trace, :number) ? "\n\nRefs #$(trace.number)" : ""
        body = "Independent JF review: approved. Reproduction SHA-256: `$hash`. Attempt $(attempt.number).$issue"
        api(repo, "POST", "/pulls"; body=(; title, body, base, head))
    else
        only(pulls)
    end
    (; pull.number, pull.html_url, sha)
end

function publish!(attempt::RepairAttempt)
    repo = attempt.worker.repository
    (; base, revision) = readjson(artifact(attempt, "base.json"))
    current = api(repo, "GET", "/git/ref/heads/$(HTTP.escapeuri(base))").object.sha
    if current == revision
        pull = openrepair(repo, attempt, base, revision)
        inputs = (; pull=string(pull.number), head=pull.sha, base=revision)
        run = api(repo, "POST", "/actions/workflows/repair.yml/dispatches"; body=(; ref=base, inputs))
        dispatch = (; pull, run.workflow_run_id, run.html_url)
        decision!(attempt, :dispatch, true, dispatch)
        observe!(attempt, dispatch)
    else
        decision!(attempt, :stale, false, (; revision, current))
    end
end

function observe!(attempt::RepairAttempt, dispatch)
    repo = attempt.worker.repository
    id = dispatch.workflow_run_id
    path = "/actions/runs/$id"
    run = api(repo, "GET", path)
    while run.status != "completed"
        sleep(repairoptions(attempt).poll_seconds)
        run = api(repo, "GET", path)
    end
    jobs = [(; job.name, job.conclusion, job.html_url) for job in api(repo, "GET", "$path/jobs").jobs]
    released = run.conclusion == "success" && any(job -> job.name == "Release" && job.conclusion == "success", jobs)
    pull = api(repo, "GET", "/pulls/$(dispatch.pull.number)")
    if pull.state == "open" && pull.head.sha == dispatch.pull.sha
        api(repo, "PATCH", "/pulls/$(pull.number)"; body=(; state="closed"))
    end
    logs = if any(job -> job.conclusion == "failure", jobs)
        output = repo.run(`$(repo.gh) run view $id --repo github.com/$(repo.slug) --log-failed`)
        write(artifact(attempt, "workflow.log"), output)
        last(output, repairoptions(attempt).diagnosis_bytes)
    end
    evidence = (; dispatch, run.conclusion, jobs, logs, pull.merged, pull.merge_commit_sha)
    decision!(attempt, :release, released && pull.merged && pull.head.sha == dispatch.pull.sha, evidence)
end

function escalate!(repo, trace, reports, id)
    stages = join((report.stage for report in reports), ", ")
    runs = join((report.evidence.dispatch.html_url for report in reports if report.stage == "release"), '\n')
    body = "JF exhausted $(length(reports)) attempts. Stages: $stages.\n\n$runs\n\n<!-- jf:$id -->"
    issue = if haskey(trace, :number)
        api(repo, "POST", "/issues/$(trace.number)/comments"; body=(; body))
    else
        api(repo, "POST", "/issues"; body=(; trace.title, body))
    end
    (; issue.html_url)
end
