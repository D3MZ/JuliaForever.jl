struct Publication
    route::Symbol
    url::Union{Nothing,String}
end

struct RepairRepository{F}
    gh::String
    slug::String
    run::F
end

function commandoutput(command)
    mktemp() do path, log
        process, expired = shellrun(command, log, DEFAULTS.performance.request_seconds; errors=devnull)
        !expired && success(process) ? read(path, String) : nothing
    end
end

function buildrevision()
    if appbinary() !== nothing
        release = basename(dirname(Sys.BINDIR))
        return occursin(r"\A[0-9a-f]{40}\z", release) ? release : nothing
    end
    git = Sys.which("git")
    git === nothing && return nothing
    root = packagepath()
    dirty = commandoutput(`$git -C $root status --porcelain --untracked-files=normal -- src Project.toml bin ext`)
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

proof(result::VerifiedRepair) = "Verified on attempt $(result.attempts). Independent before/after replay:"
proof(result::Exhausted) = "Exhausted $(result.attempts) source repair attempts. Verification outcomes:"
function repairbody(payload, result)
    """
    $(proof(result))

    ```json
    $(JSON.json(result.evidence))
    ```

    Diagnostic trace supplied to the repair agent:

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

function runtimefiles(repo, sha)
    tree = api(repo, "GET", "/git/trees/$sha")
    tree === nothing && return nothing
    Dict(entry.path => entry.sha for entry in tree.tree if entry.path in ("src", "Project.toml", "Manifest.toml", "bin", "ext"))
end

function samebuild(repo, revision, head)
    head == revision && return true
    source = runtimefiles(repo, revision)
    source !== nothing && source == runtimefiles(repo, head)
end

function openrepair(repo, metadata, sha, patch::VerifiedRepair, body)
    target = contributor(repo, metadata)
    target === nothing && return nothing
    parent = api(repo, "GET", "/git/commits/$sha")
    parent === nothing && return nothing
    entries = [(; change.path, mode="100644", type="blob", change.content) for change in patch.changes]
    tree = api(target, "POST", "/git/trees"; body=(; base_tree=parent.tree.sha, tree=entries))
    tree === nothing && return nothing
    title = patch.title
    commit = api(target, "POST", "/git/commits"; body=(; message=title, tree=tree.sha, parents=[sha]))
    commit === nothing && return nothing
    branch = "jf/repair-$(uuid4())"
    api(target, "POST", "/git/refs"; body=(ref="refs/heads/$branch", sha=commit.sha)) === nothing && return nothing
    base = metadata.default_branch
    head = target.slug == repo.slug ? branch : "$(first(split(target.slug, '/'))):$branch"
    pull = api(repo, "POST", "/pulls"; body=(; title, body, base, head))
    if pull === nothing
        owner = first(split(target.slug, '/'))
        existing = api(repo, "GET", "/pulls?state=open&head=$(HTTP.escapeuri("$owner:$branch"))")
        existing === nothing && return nothing
        pull = isempty(existing) ? nothing : first(existing)
    end
    if pull === nothing
        api(target, "DELETE", "/git/refs/heads/$branch")
        nothing
    else
        Publication(:pull_request, pull.html_url), pull.number, commit.sha, sha
    end
end

function mergepull(repo, metadata, (opened, number, sha, base))
    canpush(metadata) || return opened
    current = api(repo, "GET", "/git/ref/heads/$(HTTP.escapeuri(metadata.default_branch))")
    current !== nothing && samebuild(repo, base, current.object.sha) || return opened
    styles = ((:allow_squash_merge, "--squash"), (:allow_merge_commit, "--merge"), (:allow_rebase_merge, "--rebase"))
    strategy = findfirst(style -> get(metadata, first(style), false), styles)
    flags = strategy === nothing ? String[] : [last(styles[strategy])]
    command = `$(repo.gh) pr merge $number --repo github.com/$(repo.slug) --match-head-commit $sha $flags`
    direct = repo.run(command)
    automatic = direct === nothing && get(metadata, :allow_auto_merge, false) && repo.run(`$command --auto`) !== nothing
    current = api(repo, "GET", "/pulls/$number")
    merged = current !== nothing && get(current, :merged, false)
    Publication(merged ? :merged : automatic ? :auto_merge : :pull_request, opened.url)
end

function publishrepair(repo::RepairRepository, trace, payload, revision, result)
    metadata = api(repo, "GET", "")
    metadata === nothing && return Publication(:local, nothing)
    ref = api(repo, "GET", "/git/ref/heads/$(HTTP.escapeuri(metadata.default_branch))")
    ref === nothing && return Publication(:local, nothing)
    sha = ref.object.sha
    samebuild(repo, revision, sha) || return Publication(:stale, nothing)
    publishrepair(repo, metadata, sha, trace, result, repairbody(payload, result))
end

function publishrepair(repo, metadata, sha, trace, patch::VerifiedRepair, body)
    pull = openrepair(repo, metadata, sha, patch, body)
    pull === nothing ? Publication(:local, nothing) : mergepull(repo, metadata, pull)
end

function publishrepair(repo, metadata, sha, trace, ::Exhausted, body)
    issue = get(metadata, :has_issues, false) ? api(repo, "POST", "/issues"; body=(; title=incidenttitle(trace), body)) : nothing
    issue === nothing ? Publication(:local, nothing) : Publication(:issue, issue.html_url)
end

function publishrepair(trace, payload, revision, patch, settings)
    gh = Sys.which("gh")
    gh === nothing ? Publication(:local, nothing) : publishrepair(RepairRepository(gh, settings.repository, commandoutput), trace, payload, revision, patch)
end
