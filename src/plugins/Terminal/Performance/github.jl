struct Publication
    route::Symbol
    url::Union{Nothing,String}
end

struct RepairRepository{F}
    gh::String
    slug::String
    run::F
end

function buildrevision()
    if appbinary() !== nothing
        release = basename(dirname(Sys.BINDIR))
        return occursin(r"\A[0-9a-f]{40}\z", release) ? release : nothing
    end
    git = Sys.which("git")
    git === nothing && return nothing
    root = packagepath()
    dirty = commandoutput(`$git -C $root status --porcelain --untracked-files=normal -- src Project.toml`)
    dirty == "" || return nothing
    result = commandoutput(`$git -C $root rev-parse HEAD`)
    result === nothing ? nothing : String(strip(result))
end

api(repo::RepairRepository, method, path; body=nothing) = request(repo, method, "repos/$(repo.slug)$path", body)
function request(repo::RepairRepository, method, path, body)
    command = `$(repo.gh) api --hostname github.com --method $method $path`
    result = if body === nothing
        repo.run(command)
    else
        mktemp() do file, stream
            JSON.print(stream, body)
            close(stream)
            repo.run(`$command --input $file`)
        end
    end
    result === nothing || isempty(result) ? nothing : jsoninput(result)
end

function repaired(source)
    token = "\nboot_after_animation = false\n"
    count(token, source) == 1 ? replace(source, token => "\nboot_after_animation = true\n") : nothing
end

function repairbody(payload, evidence::StartupEvidence)
    """
    Staging startup work passed an isolated before/after replay (nanoseconds):

    ```json
    $(JSON.json(evidence))
    ```

    Frame trace supplied to the repair agent:

    ```json
    $payload
    ```
    """
end

canpush(metadata) = get(get(metadata, :permissions, (;)), :push, false)

function contributor(repo::RepairRepository, metadata)
    canpush(metadata) && return repo
    user = request(repo, "GET", "user", nothing)
    user === nothing && return nothing
    fork = RepairRepository(repo.gh, "$(user.login)/$(metadata.name)", repo.run)
    current = api(fork, "GET", "")
    current !== nothing && canpush(current) && get(get(current, :parent, (;)), :full_name, nothing) == repo.slug ? fork : nothing
end

function patch(repo, metadata, revision, title, body)
    target = contributor(repo, metadata)
    target === nothing && return nothing
    base = metadata.default_branch
    ref = api(repo, "GET", "/git/ref/heads/$(HTTP.escapeuri(base))")
    ref !== nothing && ref.object.sha == revision || return nothing
    path = "src/defaults.toml"
    current = api(repo, "GET", "/contents/$path?ref=$revision")
    current === nothing && return nothing
    fixed = repaired(String(base64decode(current.content)))
    fixed === nothing && return nothing
    branch = "jf/performance-$(uuid4())"
    api(target, "POST", "/git/refs"; body=(ref="refs/heads/$branch", sha=revision)) === nothing && return nothing
    commit = api(target, "PUT", "/contents/$path"; body=(message=title, content=base64encode(fixed), sha=current.sha, branch))
    head = target.slug == repo.slug ? branch : "$(first(split(target.slug, '/'))):$branch"
    pull = commit === nothing ? nothing : api(repo, "POST", "/pulls"; body=(; title, body, base, head))
    if pull === nothing
        api(target, "DELETE", "/git/refs/heads/$branch")
        nothing
    elseif canpush(metadata)
        mergepull(repo, metadata, pull, commit.commit.sha)
    else
        Publication(:pull_request, pull.html_url)
    end
end

function mergepull(repo, metadata, pull, sha)
    styles = ((:allow_squash_merge, "--squash"), (:allow_merge_commit, "--merge"), (:allow_rebase_merge, "--rebase"))
    strategy = findfirst(style -> get(metadata, first(style), false), styles)
    flags = strategy === nothing ? String[] : [last(styles[strategy])]
    auto = get(metadata, :allow_auto_merge, false)
    auto && push!(flags, "--auto")
    result = repo.run(`$(repo.gh) pr merge $(pull.number) --repo github.com/$(repo.slug) --match-head-commit $sha $flags`)
    result === nothing && return Publication(:pull_request, pull.html_url)
    current = api(repo, "GET", "/pulls/$(pull.number)")
    merged = current !== nothing && get(current, :merged, false)
    Publication(merged ? :merged : auto ? :auto_merge : :pull_request, pull.html_url)
end

function publishrepair(repo::RepairRepository, trace, payload, revision, evidence::StartupEvidence)
    metadata = api(repo, "GET", "")
    metadata === nothing && return Publication(:local, nothing)
    area = trace.phase === IntroFrames ? "intro" : "terminal"
    title = "JF $area dropped below half its target frame rate"
    body = repairbody(payload, evidence)
    pull = patch(repo, metadata, revision, "Stage startup work after the animated intro", body)
    pull === nothing || return pull
    issue = get(metadata, :has_issues, false) ? api(repo, "POST", "/issues"; body=(; title, body)) : nothing
    issue === nothing ? Publication(:local, nothing) : Publication(:issue, issue.html_url)
end

function publishrepair(trace, payload, revision, evidence)
    gh = Sys.which("gh")
    gh === nothing ? Publication(:local, nothing) : publishrepair(RepairRepository(gh, DEFAULTS.performance.repository, commandoutput), trace, payload, revision, evidence)
end
