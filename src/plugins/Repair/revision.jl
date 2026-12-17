struct Revision
    id::String
    path::String
    commits::Set{String}
end

function buildrevision()
    root = buildsource()
    if !isnothing(appbinary())
        open(readline, joinpath(root, "commits"))
    elseif ispath(joinpath(root, ".git"))
        head = readchomp(`git -C $root rev-parse HEAD`)
        dirty = commandoutput(`git -C $root status --porcelain -- src Project.toml ext`)
        isempty(dirty) ? head : "$head-dirty"
    else
        APP_VERSION
    end
end

function installation(service)
    root = buildsource()
    commits = if !isnothing(appbinary())
        readlines(joinpath(root, "commits"))
    elseif ispath(joinpath(root, ".git"))
        readlines(`git -C $root rev-list HEAD`)
    else
        String[]
    end
    Revision(service.revision(), root, Set(commits))
end

function comparison(installed, upstream)
    common = count(in(upstream.commits), installed.commits)
    relation = if endswith(installed.id, "-dirty")
        :dirty
    elseif installed.id == upstream.id
        :same
    elseif installed.id in upstream.commits
        :upstream_ahead
    elseif upstream.id in installed.commits
        :installed_ahead
    elseif iszero(common)
        :unknown
    else
        :diverged
    end
    git = `git -C $(upstream.path) --work-tree=$(installed.path)`
    paths = readlines(`$git diff --name-only HEAD -- Project.toml src ext`)
    added = readlines(`$git ls-files --others --exclude-standard -- Project.toml src ext`)
    (; installed=installed.id, relation, installed_only=length(installed.commits)-common,
        upstream_only=length(upstream.commits)-common, paths=append!(paths, added))
end

function instantiate!(attempt, path)
    run(external(`$(attempt.worker.runtime.julia) --startup-file=no --project=$path -e 'using Pkg; Pkg.instantiate()'`))
    path
end

function archive!(attempt, path, source, id)
    mkdir(path)
    run(pipeline(`git -C $(source.path) archive $id AGENTS.md Project.toml src ext`, `tar -xf - -C $path`))
    instantiate!(attempt, path)
end

function original!(attempt, path, installed, upstream)
    trace = attempt.trace
    id = get(trace, :revision, upstream.id)
    if id == upstream.id
        upstream.path
    elseif !haskey(trace, :number) && id == installed.id
        snapshot(installed.path, mkdir(path))
        cp(joinpath(installed.path, "AGENTS.md"), joinpath(path, "AGENTS.md"))
        path
    elseif id in upstream.commits
        archive!(attempt, path, upstream, id)
    elseif haskey(trace, :number)
        # An external report cannot select private revisions from the local repository.
        upstream.path
    elseif id in installed.commits && ispath(joinpath(installed.path, ".git"))
        archive!(attempt, path, installed, id)
    end
end

function checkout!(attempt, root, installed=installation(attempt.worker.service))
    repo = attempt.worker.repository
    path = joinpath(root, "upstream")
    repo.run(`$(repo.gh) repo clone github.com/$(repo.slug) $path -- --single-branch --no-tags --filter=blob:none`)
    commits = readlines(`git -C $path rev-list HEAD`)
    upstream = Revision(first(commits), path, Set(commits))
    base = readchomp(`git -C $path branch --show-current`)
    original = original!(attempt, joinpath(root, "original"), installed, upstream)
    origin = original == path ? upstream.id : attempt.trace.revision
    save!(artifact(attempt, "base.json"), (; base, revision=upstream.id, origin, comparison(installed, upstream)...))
    if !isnothing(original) && original != path
        diff = artifact(attempt, "upstream.diff")
        run(`git -C $path --work-tree=$original diff -R --output=$diff HEAD -- Project.toml src ext`)
    end
    instantiate!(attempt, path)
    original, upstream
end
