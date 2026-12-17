struct Proposal
    route::Symbol
    revision::String
    source::String
    html_url::String
end

progress(attempt::RepairAttempt, file) = artifact(attempt, joinpath("progress", file))

stamp(::Nothing) = nothing
function stamp(path)
    head = readchomp(`git -C $path rev-parse HEAD`)
    status = read(`git -C $path status --porcelain -- src ext Project.toml`)
    if isempty(status)
        head
    else
        files = Iterators.flatten((("Project.toml",), sources(realpath(path))))
        fingerprint = digest([(file, bytes2hex(open(sha256, joinpath(path, file)))) for file in files])
        "$head-$fingerprint"
    end
end

function references(attempt, base, revision)
    work = stamp(development(repairoptions(attempt)))
    (; base, revision, work, pulls=pulls(attempt.worker.repository, base))
end

function current!(attempt, branch=access(attempt.worker.repository).defaultBranchRef)
    current = references(attempt, branch.name, branch.target.oid)
    file = progress(attempt, "refs.json")
    isfile(file) && current == readjson(file) || decision!(attempt, :stale, false, current)
end

function reports!(attempt)
    repo = attempt.worker.repository
    atomicwrite(progress(attempt, "reports.jsonl")) do io
        for issue in pages(repo, "/issues?state=all")
            fields = ("number", "state", "title", "body", "html_url")
            println(io, JSON.json(Dict(key => issue[key] for key in fields)))
        end
        for comment in pages(repo, "/issues/comments")
            println(io, JSON.json((; html_url=comment["html_url"], body=comment["body"])))
        end
    end
end

# Project the shared queue into each disposable workspace, never another job's private trace or conversation.
function attempts!(attempt, root)
    atomicwrite(joinpath(root, "attempts.jsonl")) do io
        for dir in incidents(attempt.worker.service)
            trace = readjson(joinpath(dir, "task.json"))
            for entry in filter(startswith("attempt-"), readdir(dir))
                path = joinpath(dir, entry)
                decision = joinpath(path, "decision.json")
                if path != attempt.directory && isfile(decision)
                    result = readjson(decision)
                    name = "$(basename(dir))-$entry"
                    patch = joinpath(path, "candidate.diff")
                    script = joinpath(path, "reproduce.jl")
                    haspatch = isfile(patch) && !iszero(filesize(patch))
                    hasscript = dir == dirname(attempt.directory) && isfile(script) && !iszero(filesize(script))
                    haspatch && cp(patch, joinpath(root, "$name.diff"))
                    hasscript && cp(script, joinpath(root, "$name.jl"))
                    reference = (key => result.evidence[key] for key in (:route, :revision, :html_url) if haskey(result.evidence, key))
                    println(io, JSON.json((; name, trace.title, result.stage, result.passed, patch=haspatch, reproducer=hasscript, reference...)))
                end
            end
        end
    end
end

function proposal!(attempt, upstream, pull)
    git = `git -C $(upstream.path)`
    run(`$git fetch --no-tags origin $(pull.revision)`)
    diff = progress(attempt, "pull-$(pull.number).diff")
    run(`$git diff --output=$diff $(upstream.id)...$(pull.revision) -- Project.toml src ext`)
    pair = IOBuffer("$(upstream.id) $(pull.revision)\n")
    merge = read(pipeline(`$git merge-tree --write-tree --stdin --no-messages --name-only -z`; stdin=pair), String)
    clean, tree, _ = split(merge, '\0'; limit=3)
    # Only replay clean, representable source changes. Other proposals remain available for inspection.
    if clean == "1"
        raw = read(`$git diff --raw --no-renames --no-abbrev -z $(upstream.id) $tree -- Project.toml src ext`, String)
        entries = Iterators.partition(eachsplit(raw, '\0'; keepempty=false), 2)
        changes = [(; path, mode=split(flags)[2]) for (flags, path) in entries]
        if !isempty(changes) && all(change -> change.mode == "100644" && editable(change.path), changes)
            source = snapshot(upstream.path, mkdir(joinpath(dirname(upstream.path), "pull-$(pull.number)")))
            patch = (SourceChange(change.path, read(`$git show $tree:$(change.path)`, String)) for change in changes)
            Proposal(:pull, pull.revision, apply!(source, patch), pull.html_url)
        end
    end
end

function inherit!(attempt, upstream, installed=installation(attempt.worker.service))
    base = readjson(artifact(attempt, "base.json"))
    refs = references(attempt, base.base, base.revision)
    save!(progress(attempt, "refs.json"), refs)
    reports!(attempt)
    run(pipeline(`git -C $(upstream.path) log --oneline HEAD`; stdout=progress(attempt, "upstream.log")))
    proposals = Proposal[]
    if base.origin in installed.commits && installed.id != base.origin && installed.id ∉ upstream.commits
        difference(progress(attempt, "installed.diff"), upstream.path, installed.path)
        push!(proposals, Proposal(:installed, installed.id, installed.path, ""))
    end
    path = development(repairoptions(attempt))
    if !isnothing(path)
        run(pipeline(`git -C $path log --oneline HEAD`; stdout=progress(attempt, "development.log")))
        if path != realpath(installed.path) && refs.work ∉ (base.origin, installed.id, upstream.id)
            root = mkdir(joinpath(dirname(upstream.path), "development"))
            source = snapshot(path, root; environment=installed.path)
            difference(progress(attempt, "development.diff"), upstream.path, source)
            if refs.work ∉ upstream.commits && base.origin in readlines(`git -C $path rev-list HEAD`)
                push!(proposals, Proposal(:development, refs.work, source, ""))
            end
        end
    end
    for pull in refs.pulls
        proposal = proposal!(attempt, upstream, pull)
        # A PR replayed over an older base cannot certify a newer installation.
        if !isnothing(proposal) && base.origin in upstream.commits
            push!(proposals, proposal)
        end
    end
    proposals
end

function reuse!(attempt, proposal)
    name = "$(proposal.route)-$(proposal.revision)"
    baseline = readjson(artifact(attempt, "baseline.json")).evidence
    samples = measurements(attempt, proposal.source, (), name)
    correct, evidence = replay(baseline, samples, attempt.trace)
    save!(progress(attempt, "$name.json"), (; correct, evidence.after, evidence.expected, evidence.limit))
    if correct
        passed, live = exercise(attempt, proposal.source, (), "$name-live")
        save!(progress(attempt, "$name-live.json"), live)
        passed && current!(attempt) && decision!(attempt, :resolved, true, (; proposal.route, proposal.revision, proposal.html_url, live))
    else
        false
    end
end
