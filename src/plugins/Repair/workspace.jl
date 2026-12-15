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
    for path in ("src", "ext", "bin", "Project.toml", "Manifest.toml")
        cp(joinpath(source, path), joinpath(root, path))
    end
    root
end

struct SourceChange
    path::String
    content::String
end

function sourcefiles(root)
    files = Dict{String,String}()
    for name in ("src", "ext"), (directory, folders, entries) in walkdir(joinpath(root, name))
        any(path -> islink(joinpath(directory, path)), Iterators.flatten((folders, entries))) && error("Source links are not allowed.")
        for entry in entries
            file = joinpath(directory, entry)
            files[replace(relpath(file, root), '\\' => '/')] = file
        end
    end
    files
end

function changes(source, work)
    original, proposed = sourcefiles(source), sourcefiles(work)
    issubset(keys(original), keys(proposed)) || error("Repair cannot remove source files.")
    patch = SourceChange[]
    for (path, file) in proposed
        content = read(file, String)
        haskey(original, path) && read(original[path], String) == content && continue
        allowed = occursin(r"\A(?:src|ext)/(?:[\w-]+/)*[\w-]+\.(?:jl|js|css|html)\z", path) || path == "src/defaults.toml"
        allowed && isvalid(content) && !occursin('\0', content) || error("Not a runtime text file: $path")
        startswith(path, "src/plugins/Repair/") && error("A repair cannot change its own verifier or publisher.")
        push!(patch, SourceChange(path, content))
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
