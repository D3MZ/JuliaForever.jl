struct RepairRepository{F}
    gh::String
    slug::String
    run::F
end

commandoutput(command) = read(command, String)

function api(repo::RepairRepository, method, path; body=nothing, permission=false)
    command = `$(repo.gh) api --hostname github.com -H 'X-GitHub-Api-Version: 2026-03-10' --method $method repos/$(repo.slug)$path`
    response = if body === nothing
        repo.run(command)
    else
        mktemp() do file, stream
            JSON.print(stream, body)
            close(stream)
            request = `$command --input $file`
            repo.run(permission ? ignorestatus(request) : request)
        end
    end
    jsoninput(response)
end

# A repository role alone does not imply that the token can dispatch Actions,
# write a branch, create a fork or open an issue. Keep GitHub's permission
# decisions as data, including the original response in the local record.
denied(response) = get(response, :status, "") in ("403", "404", "422")

function access(repo::RepairRepository)
    owner, name = split(repo.slug, '/')
    query = raw"""query($owner: String!, $name: String!) {
      repository(owner: $owner, name: $name) {
        viewerPermission viewerCanCreateIssues forkingAllowed isArchived
        defaultBranchRef { name target { oid } }
      }
    }"""
    data = jsoninput(repo.run(`$(repo.gh) api --hostname github.com graphql -f query=$query -f owner=$owner -f name=$name`))
    data.data.repository
end

function contributor(repo, rights)
    if !rights.isArchived
        if rights.viewerPermission in ("ADMIN", "MAINTAIN", "WRITE")
            repo
        elseif rights.forkingAllowed
            fork = api(repo, "POST", "/forks"; body=(; default_branch_only=true), permission=true)
            denied(fork) ? fork : RepairRepository(repo.gh, fork.full_name, repo.run)
        end
    end
end

function pages(repo::RepairRepository, path)
    url = "repos/$(repo.slug)$path"
    Iterators.flatten(JSON.parse(repo.run(`$(repo.gh) api --hostname github.com --paginate --slurp $url`)))
end

function issues(repo::RepairRepository)
    results = pages(repo, "/issues?state=open&sort=created&direction=asc")
    (issue for issue in results if !haskey(issue, "pull_request"))
end

function pulls(repo, base)
    results = pages(repo, "/pulls?state=open&base=$(HTTP.escapeuri(base))&sort=created&direction=asc")
    Tuple((; number=row["number"], revision=row["head"]["sha"], title=row["title"], html_url=row["html_url"]) for row in results)
end

report(issue) = match(r"(?:```json\R(\{[^\r\n]*\})\R```\s*)?<!-- jf:([a-f0-9]{64}) -->", something(issue["body"], ""))

function issuetrace(issue, marker)
    source = (; component=:github, number=issue["number"], title=issue["title"], body=issue["body"], html_url=issue["html_url"])
    # Only project public incident fields; a report cannot supply a private log path.
    data = isnothing(marker) || isnothing(marker[1]) ? (;) : jsoninput(marker[1])
    if get(data, :trigger, "") == "slow"
        (; source..., data.revision, data.trigger, data.operation, data.duration_ns, data.limit_ns)
    elseif get(data, :trigger, "") == "failure"
        (; source..., data.revision, data.trigger, data.exception, data.stack, limit_ns=nothing)
    else
        (; source..., trigger=:issue, limit_ns=nothing)
    end
end

function ingest!(service, repo)
    for issue in issues(repo)
        marker = report(issue)
        # A report from this queue already has a job, including its completed attempts.
        external = isnothing(marker) ? any(label -> label["name"] == service.settings.issue_label, issue["labels"]) : !isfile(joinpath(service.directory, marker[2], "task.json"))
        if external
            trace = issuetrace(issue, marker)
            enqueue!(service, "issue-$(trace.number)", trace)
        end
    end
end

function commit!(repo, attempt, revision, title)
    file = artifact(attempt, "commit.json")
    if !isfile(file)
        parent = api(attempt.worker.repository, "GET", "/git/commits/$revision")
        entries = [(; change.path, mode="100644", type="blob", change.content) for change in candidate(attempt)]
        tree = api(repo, "POST", "/git/trees"; body=(; base_tree=parent.tree.sha, tree=entries), permission=true)
        commit = denied(tree) ? tree : api(repo, "POST", "/git/commits"; body=(; message=title, tree=tree.sha, parents=[revision]), permission=true)
        denied(commit) || save!(file, (; commit.sha))
        commit
    else
        readjson(file)
    end
end

function openrepair(target::RepairRepository, attempt, base, revision)
    title = "Fix " * attempt.trace.title
    commit = commit!(target, attempt, revision, title)
    if denied(commit)
        commit
    else
        head = "jf/repair-$(commit.sha)"
        refs = api(target, "GET", "/git/matching-refs/heads/$head")
        ref = isempty(refs) ? api(target, "POST", "/git/refs"; body=(ref="refs/heads/$head", sha=commit.sha), permission=true) : only(refs)
        denied(ref) ? ref : pullrequest(target, attempt, base, title, head, commit.sha)
    end
end

function pullrequest(target, attempt, base, title, branch, sha)
    repo = attempt.worker.repository
    owner = first(split(target.slug, '/'))
    pulls = api(repo, "GET", "/pulls?state=all&head=$owner:$branch")
    pull = if isempty(pulls)
        hash = readjson(artifact(attempt, "baseline.json")).evidence.sha
        issue = haskey(attempt.trace, :number) ? "\n\nRefs #$(attempt.trace.number)" : ""
        body = "Independent JF review, replay, benchmarks and live verification passed. Reproduction SHA-256: `$hash`. Attempt $(attempt.number).$issue"
        head = target.slug == repo.slug ? branch : "$owner:$branch"
        api(repo, "POST", "/pulls"; body=(; title, body, base, head), permission=true)
    else
        only(pulls)
    end
    denied(pull) ? pull : (; pull.number, pull.html_url, sha)
end

function publish!(attempt::RepairAttempt)
    repo = attempt.worker.repository
    (; base, revision) = readjson(artifact(attempt, "base.json"))
    rights = access(repo)
    current = rights.defaultBranchRef
    current!(attempt, current) && begin
        target = contributor(repo, rights)
        pull = target isa RepairRepository ? openrepair(target, attempt, base, revision) : target
        if isnothing(pull) || denied(pull)
            id = basename(dirname(attempt.directory))
            report = issue!(repo, attempt.trace, id, "JF verified a repair but could not submit a pull request.", rights)
            decision!(attempt, :report, true, (; report..., permission=pull))
        elseif target.slug != repo.slug
            decision!(attempt, :pull, true, (; route=:pull, pull.html_url, pull))
        else
            dispatch!(attempt, base, revision, pull)
        end
    end
end

function dispatch!(attempt, base, revision, pull)
    repo = attempt.worker.repository
    inputs = (; pull=string(pull.number), head=pull.sha, base=revision)
    run = api(repo, "POST", "/actions/workflows/repair.yml/dispatches"; body=(; ref=base, inputs), permission=true)
    if denied(run)
        decision!(attempt, :pull, true, (; route=:pull, pull.html_url, pull, permission=run))
    else
        dispatch = (; pull, run.workflow_run_id, run.html_url)
        decision!(attempt, :dispatch, true, dispatch)
        observe!(attempt, dispatch)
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
    runs = api(repo, "GET", "$path/jobs").jobs
    jobs = [(; job.name, job.conclusion, job.html_url) for job in runs]
    released = run.conclusion == "success" && any(job -> job.name == "Release" && job.conclusion == "success", jobs)
    number = dispatch.pull.number
    pull = jsoninput(repo.run(`$(repo.gh) pr view $number --repo github.com/$(repo.slug) --json url,state,headRefOid,mergeCommit`))
    unchanged = pull.headRefOid == dispatch.pull.sha
    open = pull.state == "OPEN" && unchanged
    held = open && any(job -> job.name == "merge" && job.conclusion == "failure" &&
        any(step -> step.name == "Merge verified repair" && step.conclusion == "failure", job.steps), runs)
    if open && !held
        api(repo, "PATCH", "/pulls/$number"; body=(; state="closed"))
    end
    logs = if any(job -> job.conclusion == "failure", jobs)
        output = repo.run(`$(repo.gh) run view $id --repo github.com/$(repo.slug) --log-failed`)
        write(artifact(attempt, "workflow.log"), output)
        last(output, repairoptions(attempt).diagnosis_bytes)
    end
    evidence = (; html_url=pull.url, dispatch, run.conclusion, jobs, logs, merged=pull.state == "MERGED", pull.mergeCommit)
    if held
        decision!(attempt, :pull, true, (; route=:pull, evidence...))
    else
        decision!(attempt, :release, released && evidence.merged && unchanged, (; route=:merge, evidence...))
    end
end

function escalate!(repo, trace, reports, id)
    stages = join((report.stage for report in reports), ", ")
    runs = join((report.evidence.dispatch.html_url for report in reports if report.stage == "release"), '\n')
    issue!(repo, trace, id, "JF exhausted $(length(reports)) attempts. Stages: $stages.\n\n$runs", access(repo))
end

function slowissue(repo, title)
    matches = (issue["number"] for issue in issues(repo) if issue["title"] == title && !isnothing(report(issue)))
    match = iterate(matches)
    isnothing(match) ? nothing : first(match)
end

function issue!(repo, trace, id, summary, rights)
    if rights.viewerCanCreateIssues || haskey(trace, :number)
        fields = (:revision, :julia, :os, :arch, :trigger, :operation, :duration_ns, :limit_ns, :exception, :stack)
        details = JSON.json((; (key => trace[key] for key in fields if haskey(trace, key))...))
        body = "$summary\n\n```json\n$details\n```\n\n<!-- jf:$id -->"
        number = if haskey(trace, :number)
            trace.number
        elseif string(trace.trigger) == "slow"
            slowissue(repo, trace.title)
        end
        issue = if !isnothing(number)
            api(repo, "POST", "/issues/$number/comments"; body=(; body), permission=true)
        else
            api(repo, "POST", "/issues"; body=(; trace.title, body), permission=true)
        end
        denied(issue) ? (; route=:local, permission=issue) : (; route=:issue, issue.html_url)
    else
        (; route=:local, rights)
    end
end
