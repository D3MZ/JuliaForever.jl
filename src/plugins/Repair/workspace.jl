struct RepairRuntime
    julia::String
    depots::Vector{String}
end

# PackageCompiler exports the app's private load path and depot to every child.
# Use the external Julia installation for both probing and instantiation.
external(command) = addenv(command, "JULIA_LOAD_PATH" => "@:@stdlib", "JULIA_DEPOT_PATH" => nothing)

function RepairRuntime(settings)
    probe = "print(first(Base.julia_cmd().exec)); foreach(path -> print('\\n', path), DEPOT_PATH)"
    paths = readlines(external(`$(settings.julia) --startup-file=no -e $probe`))
    RepairRuntime(first(paths), paths[2:end])
end

buildsource() = appbinary() === nothing ? packagepath() : joinpath(dirname(Sys.BINDIR), "share", "source")

function projecttree(source, root)
    for path in ("src", "ext", "Project.toml")
        cp(joinpath(source, path), joinpath(root, path))
    end
    root
end

function snapshot(source, root; environment=source)
    projecttree(source, root)
    cp(joinpath(environment, "Manifest.toml"), joinpath(root, "Manifest.toml"))
    root
end

# Compare the source trees, including new files that don't exist in the upstream index.
function difference(path, original, candidate, patch=())
    mktempdir() do root
        projecttree(original, mkdir(joinpath(root, "original")))
        apply!(projecttree(candidate, mkdir(joinpath(root, "candidate"))), patch)
        diff = Cmd(`git diff --no-index -- original candidate`; dir=root)
        atomicwrite(path) do io
            run(pipeline(ignorestatus(diff); stdout=io))
        end
    end
end

struct SourceChange
    path::String
    content::String
end

function sources(root)
    tree = Iterators.flatmap(name -> walkdir(joinpath(root, name)), ("src", "ext"))
    files = (joinpath(directory, name) for (directory, _, files) in tree for name in files)
    (relpath(file, root) for file in files if isfile(file) && realpath(file) == file)
end

function editable(path)
    occursin(r"\A(?:src|ext)/(?!plugins/Repair/)(?:[\w-]+/)*[\w-]+\.(?:jl|js|css|html)\z"i, path)
end

function changes(source, work)
    root = realpath(work)
    paths = Iterators.filter(editable, sources(root))
    patch = SourceChange[]
    for path in paths
        original = joinpath(source, path)
        content = read(joinpath(root, path), String)
        if isvalid(content) && !occursin('\0', content) && (!isfile(original) || content != read(original, String))
            push!(patch, SourceChange(path, content))
        end
    end
    patch
end

function apply!(root, patch)
    for change in patch
        path = joinpath(root, change.path)
        mkpath(dirname(path))
        write(path, change.content)
    end
    root
end

function isolate(::Val{:Darwin}, command, runtime, root, network)
    readable = join(("(subpath $(repr(path)))" for path in (root, runtime.depots..., dirname(dirname(runtime.julia)))), " ")
    profile = """
    (version 1)
    (allow default)
    (deny file-read-data (subpath $(repr(homedir()))) (subpath $(repr(realpath(tempdir())))))
    (allow file-read-data $readable)
    (deny file-write*)
    (allow file-write* (subpath $(repr(root))) (literal "/dev/null"))
    (deny mach-lookup (global-name "com.apple.securityd"))
    $(network ? "" : "(deny network*) (allow network* (local ip \"localhost:*\") (remote ip \"localhost:*\"))")
    """
    `sandbox-exec -p $profile $command`
end

function isolate(::Val{:Linux}, command, runtime, root, network)
    mounts = String[]
    for path in (runtime.depots..., dirname(dirname(runtime.julia)))
        isdir(path) && append!(mounts, ("--ro-bind", path, path))
    end
    access = network ? `--share-net` : ``
    `bwrap --die-with-parent --unshare-all $access --ro-bind / / --dev /dev --proc /proc --tmpfs $(homedir()) --tmpfs /tmp $mounts --bind $root $root --chdir $root $command`
end

function runisolated(runtime, directory, code, seconds, log; credentials=Dict{String,String}())
    root = realpath(directory)
    depot = join((joinpath(root, ".depot"), runtime.depots...), ':')
    env = Dict("HOME" => root, "PATH" => dirname(runtime.julia) * ":" * ENV["PATH"], "TMPDIR" => root,
        "JULIA_DEPOT_PATH" => depot, "JULIA_LOAD_PATH" => "@:@stdlib", "JF_REPAIR" => "1")
    command = `$(runtime.julia) --startup-file=no --project=. -e $code`
    isolated = isolate(Val(Sys.KERNEL), command, runtime, root, !isempty(credentials))
    open(log, "w") do io
        process, _ = shellrun(setenv(isolated, merge(env, credentials); dir=root), io, seconds)
        process
    end
end
