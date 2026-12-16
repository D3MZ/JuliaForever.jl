using Base64: base64encode

abstract type UnixPlatform end
struct Posix <: UnixPlatform end
struct Linux <: UnixPlatform end
struct MacOS <: UnixPlatform end
struct Windows end

struct SSH{S}
    host::String
    system::S
    executable::String
    project::String
    config::String
    install::Vector{String}
    timeout::Int
    restart_seconds::Int
    restart_attempts::Int
end

platform(::Val{:posix}) = Posix()
platform(::Val{:linux}) = Linux()
platform(::Val{:macos}) = MacOS()
platform(::Val{:windows}) = Windows()

function SSH(; host, system, executable, project, config, install, timeout, restart_seconds, restart_attempts)
    occursin(r"^[A-Za-z0-9][A-Za-z0-9_.:@%+\[\]-]*$", host) || throw(ArgumentError("An SSH target must be a literal host or configured alias."))
    timeout > 0 || throw(ArgumentError("SSH timeout must be positive."))
    all(!isempty, (executable, project, config)) || throw(ArgumentError("Remote Julia executable, project, and configuration paths are required."))
    all(value -> !any(iscntrl, value), (executable, project, config)) || throw(ArgumentError("Remote paths must not contain control characters."))
    isinteger(restart_seconds) && restart_seconds > 0 && isinteger(restart_attempts) && restart_attempts > 0 || throw(ArgumentError("Service restart seconds and attempts must be positive integers."))
    target = platform(Val(Symbol(system)))
    validate(target, (executable, project, config))
    restartpolicy(target, restart_seconds)
    SSH(String(host), target, String(executable), String(project), String(config), String[install...], Int(timeout), Int(restart_seconds), Int(restart_attempts))
end

isabsolute(path, ::UnixPlatform) = startswith(path, '/')
isabsolute(path, ::Windows) = occursin(r"^(?:[A-Za-z]:[\\/]|[\\/]{2}[^\\/]+[\\/][^\\/]+(?:[\\/]|$))", path)

function validate(system::Posix, paths)
    executable, project, config = paths
    all(path -> isabsolute(path, system), (project, config)) && (isabsolute(executable, system) || !occursin('/', executable)) ||
        throw(ArgumentError("POSIX requires absolute project/config paths and an absolute executable or PATH command name."))
    paths
end

function validate(system::Union{Linux,MacOS,Windows}, paths)
    all(path -> isabsolute(path, system), paths) || throw(ArgumentError("Supervised peers require native absolute executable, project and configuration paths."))
    paths
end

restartpolicy(::UnixPlatform, seconds) = seconds
function restartpolicy(::Windows, seconds)
    60 <= seconds <= 31 * 24 * 60 * 60 || throw(ArgumentError("Windows Task Scheduler requires restart_seconds from 60 seconds to 31 days."))
    seconds
end

function discover(path; hosts=String[])
    aliases = String[hosts...]
    paths = isfile(path) ? [abspath(path)] : String[]
    visited = Set{String}()
    for config in paths
        push!(visited, config)
        for line in eachline(config)
            fields = split(strip(first(split(line, '#'; limit=2))))
            isempty(fields) && continue
            directive = lowercase(first(fields))
            for value in Iterators.drop(fields, 1)
                literal = !occursin(r"[*?!\[\]]", value)
                if directive == "host" && literal
                    push!(aliases, value)
                elseif directive == "include" && literal
                    included = abspath(dirname(config), expanduser(value))
                    isfile(included) && included ∉ visited && included ∉ paths && push!(paths, included)
                end
            end
        end
    end
    sort!(unique!(aliases))
end

quotevalue(value, ::UnixPlatform) = "'" * replace(value, "'" => "'\"'\"'") * "'"
quotevalue(value, ::Windows) = "'" * replace(value, "'" => "''") * "'"
commandline(arguments, system) = join((quotevalue(value, system) for value in arguments), " ")
encoded(script) = base64encode(reinterpret(UInt8, htol.(transcode(UInt16, script))))
remote(script, ::UnixPlatform) = script
remote(script, ::Windows) = "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand " * encoded(script)

function command(plan::SSH, script)
    Cmd(["ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=$(plan.timeout)", "--", plan.host, remote(script, plan.system)])
end

struct Provision
    host::String
    operation::String
    success::Bool
    exitcode::Int
    timedout::Bool
    output::String
end

function execute(plan::SSH, operation, script; input=devnull)
    output = IOBuffer()
    process = run(pipeline(ignorestatus(command(plan, script)); stdin=input, stdout=output, stderr=output); wait=false)
    expired = Ref(false)
    timer = Timer(plan.timeout) do _
        expired[] = process_running(process)
        expired[] && kill(process)
    end
    try
        wait(process)
    finally
        close(timer)
        process_running(process) && kill(process)
    end
    Provision(plan.host, operation, success(process) && !expired[], process.exitcode, expired[], String(take!(output)))
end

juliacommand(plan, script) = [plan.executable, "--project=$(plan.project)", "--startup-file=no", "-e", script]
invocation(arguments, system::UnixPlatform) = commandline(arguments, system)
invocation(arguments, system::Windows) = "& " * commandline(arguments, system)
probe(plan::SSH; script) = execute(plan, "probe", invocation(juliacommand(plan, script), plan.system))

function prepare(plan::SSH{<:UnixPlatform})
    directory = quotevalue(dirname(plan.config), plan.system)
    ["set -eu", "umask 077", "mkdir -p $directory", artifactwriter(plan.system), "writeartifact " * quotevalue(plan.config, plan.system) * " 600"]
end

function prepare(plan::SSH{Windows})
    file = quotevalue(plan.config, plan.system)
    ["\$ErrorActionPreference = 'Stop'", "New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null",
        artifactwriter(plan.system), "WriteArtifact $file ([Console]::In.ReadToEnd())"]
end

installation(plan::SSH{<:UnixPlatform}) = [invocation(plan.install, plan.system)]
installation(plan::SSH{Windows}) = [invocation(plan.install, plan.system), "if (\$LASTEXITCODE -ne 0) { exit \$LASTEXITCODE }"]

function setup(plan::SSH, script)
    install = isempty(plan.install) ? String[] : installation(plan)
    join(vcat(prepare(plan), install, service(plan, script)), "\n")
end

bootstrap(plan::SSH, configuration::AbstractString; script) = execute(plan, "bootstrap", setup(plan, script); input=IOBuffer(configuration))
wire(result::Provision) = Dict("host" => result.host, "operation" => result.operation, "success" => result.success, "exitcode" => result.exitcode, "timedout" => result.timedout, "output" => result.output)
