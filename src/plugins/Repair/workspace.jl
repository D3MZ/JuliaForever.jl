struct RepairRuntime
    julia::String
    depots::Vector{String}
end

function RepairRuntime(settings)
    # PackageCompiler's Julia already has the running build in its sysimage. It cannot load a patch.
    probe = "print(first(Base.julia_cmd().exec)); foreach(path -> print('\\n', path), DEPOT_PATH)"
    paths = readlines(`$(settings.julia) --startup-file=no -e $probe`)
    RepairRuntime(first(paths), paths[2:end])
end

buildsource() = appbinary() === nothing ? packagepath() : joinpath(dirname(Sys.BINDIR), "share", "source")

function snapshot(source, root)
    for path in ("src", "ext", "Project.toml", "Manifest.toml")
        cp(joinpath(source, path), joinpath(root, path))
    end
    root
end

struct SourceChange
    path::String
    content::String
end

function sourcepath(root, name)
    path = abspath(root, name)
    for (directory, folders, files) in walkdir(path)
        if islink(directory) || any(item -> islink(joinpath(directory, item)), Iterators.flatten((folders, files)))
            error("Source links are not allowed.")
        end
    end
    path
end

function changes(source, work)
    patch = SourceChange[]
    for name in ("src", "ext")
        before, after = sourcepath(source, name), sourcepath(work, name)
        diff = `git diff --no-index --no-ext-diff --no-textconv --no-renames --name-status -z -- $before $after`
        output = IOBuffer()
        process = run(pipeline(ignorestatus(diff); stdout=output))
        process.exitcode in (0, 1) && iszero(process.termsignal) || error("Could not compare repair sources.")
        fields = split(String(take!(output)), '\0'; keepempty=false)
        for (status, file) in Iterators.partition(fields, 2)
            status in ("A", "M") || error("Repair cannot remove or change the type of source files.")
            path = relpath(file, status == "A" ? work : source)
            allowed = occursin(r"\A(?:src|ext)/(?:[\w-]+/)*[\w-]+\.(?:jl|js|css|html)\z", path) || path == "src/defaults.toml"
            startswith(path, "src/plugins/Repair/") && error("A repair cannot change its own verifier or publisher.")
            content = read(joinpath(work, path), String)
            allowed && isvalid(content) && !occursin('\0', content) || error("Not a runtime text file: $path")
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
    (deny file-read-data (subpath $(repr(homedir()))))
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

function runisolated(runtime, directory, code, seconds; credentials=Dict{String,String}())
    root = realpath(directory)
    depot = join((joinpath(root, ".depot"), runtime.depots...), ':')
    env = Dict("HOME" => root, "PATH" => dirname(runtime.julia) * ":" * ENV["PATH"], "TMPDIR" => root,
        "JULIA_DEPOT_PATH" => depot, "JULIA_LOAD_PATH" => "@:@stdlib", "JF_REPAIR" => "1")
    command = `$(runtime.julia) --startup-file=no --project=. -e $code`
    isolated = isolate(Val(Sys.KERNEL), command, runtime, root, !isempty(credentials))
    mktemp() do file, log
        process, expired = shellrun(setenv(isolated, merge(env, credentials); dir=root), log, seconds)
        expired && error("Repair process exceeded $seconds seconds.")
        success(process) || error(first(tail(log, ShellSettings())))
    end
end
