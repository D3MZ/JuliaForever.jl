struct Publication
    route::Symbol
    url::Union{Nothing,String}
end

struct RepairRepository{F}
    gh::String
    slug::String
    run::F
end

commandoutput(command) = read(command, String)

function buildrevision()
    if isnothing(appbinary())
        root = packagepath()
        dirty = commandoutput(`git -C $root status --porcelain --untracked-files=normal -- src Project.toml ext`)
        isempty(dirty) ? String(strip(commandoutput(`git -C $root rev-parse HEAD`))) : nothing
    else
        release = basename(dirname(Sys.BINDIR))
        occursin(r"\A[0-9a-f]{40}\z", release) ? release : nothing
    end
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
    jsoninput(result)
end

proof(result::VerifiedRepair) = "Verified on attempt $(result.attempts). Independent before/after replay:"
proof(result::Exhausted) = "Exhausted $(result.attempts) source repair attempts. Verification outcomes:"
jsonblock(value) = "```json\n$value\n```"
repairbody(payload, result) = join((proof(result), jsonblock(JSON.json(result.evidence)), "Diagnostic trace supplied to the repair agent:", jsonblock(payload)), "\n\n") * "\n"

canpush(metadata) = get(get(metadata, :permissions, (;)), :push, false)

function contributor(repo::RepairRepository, metadata)
    if canpush(metadata)
        repo
    else
        user = request(repo, "GET", "user", nothing)
        fork = RepairRepository(repo.gh, "$(user.login)/$(metadata.name)", repo.run)
        current = api(fork, "GET", "")
        canpush(current) && current.parent.full_name == repo.slug ? fork : nothing
    end
end

function runtimefiles(repo, sha)
    tree = api(repo, "GET", "/git/trees/$sha")
    Dict(entry.path => entry.sha for entry in tree.tree if entry.path in ("src", "Project.toml", "Manifest.toml", "ext"))
end

samebuild(repo, revision, head) = head == revision || runtimefiles(repo, revision) == runtimefiles(repo, head)

function openrepair(target, repo, metadata, sha, patch::VerifiedRepair, body)
    parent = api(repo, "GET", "/git/commits/$sha")
    entries = [(; change.path, mode="100644", type="blob", change.content) for change in patch.changes]
    tree = api(target, "POST", "/git/trees"; body=(; base_tree=parent.tree.sha, tree=entries))
    title = patch.title
    commit = api(target, "POST", "/git/commits"; body=(; message=title, tree=tree.sha, parents=[sha]))
    branch = "jf/repair-$(uuid4())"
    api(target, "POST", "/git/refs"; body=(ref="refs/heads/$branch", sha=commit.sha))
    base = metadata.default_branch
    owner = first(split(target.slug, '/'))
    head = target.slug == repo.slug ? branch : "$owner:$branch"
    pull = api(repo, "POST", "/pulls"; body=(; title, body, base, head))
    Publication(:pull_request, pull.html_url), pull.number, commit.sha, sha
end

branchref(repo, metadata) = api(repo, "GET", "/git/ref/heads/$(HTTP.escapeuri(metadata.default_branch))")

function mergepull(repo, metadata, (opened, number, sha, base))
    if canpush(metadata) && samebuild(repo, base, branchref(repo, metadata).object.sha)
        mergepull(repo, metadata, opened, number, sha)
    else
        opened
    end
end

function mergepull(repo, metadata, opened, number, sha)
    styles = ((:allow_squash_merge, "--squash"), (:allow_merge_commit, "--merge"), (:allow_rebase_merge, "--rebase"))
    strategy = findfirst(style -> get(metadata, first(style), false), styles)
    flags = strategy === nothing ? String[] : [last(styles[strategy])]
    command = `$(repo.gh) pr merge $number --repo github.com/$(repo.slug) --match-head-commit $sha $flags`
    repo.run(command)
    current = api(repo, "GET", "/pulls/$number")
    Publication(current.merged ? :merged : :pull_request, opened.url)
end

function publishrepair(repo::RepairRepository, trace, payload, revision, result)
    metadata = api(repo, "GET", "")
    sha = branchref(repo, metadata).object.sha
    samebuild(repo, revision, sha) ? publishrepair(repo, metadata, sha, trace, result, repairbody(payload, result)) : Publication(:stale, nothing)
end

function publishrepair(repo, metadata, sha, trace, patch::VerifiedRepair, body)
    target = contributor(repo, metadata)
    isnothing(target) ? Publication(:local, nothing) : mergepull(repo, metadata, openrepair(target, repo, metadata, sha, patch, body))
end

function publishrepair(repo, metadata, sha, trace, ::Exhausted, body)
    issue = get(metadata, :has_issues, false) ? api(repo, "POST", "/issues"; body=(; title=incidenttitle(trace), body)) : nothing
    issue === nothing ? Publication(:local, nothing) : Publication(:issue, issue.html_url)
end

function publishrepair(trace, payload, revision, patch, settings)
    gh = Sys.which("gh")
    gh === nothing ? Publication(:local, nothing) : publishrepair(RepairRepository(gh, settings.repository, commandoutput), trace, payload, revision, patch)
end
