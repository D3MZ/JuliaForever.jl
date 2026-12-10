struct ShellTools
    root::String
end

workdir(::Any) = nothing
workdir(shell::ShellTools) = abspath(shell.root)

Base.@kwdef struct ShellSettings
    max_lines::Int = DEFAULTS.shell.max_lines
    max_bytes::Int = DEFAULTS.shell.max_bytes
    timeout_seconds::Int = DEFAULTS.shell.timeout_seconds
end

shellsettings(settings::ShellSettings) = settings
function shellsettings(values::NamedTuple)
    settings = ShellSettings(; values...)
    min(settings.max_lines, settings.max_bytes) > 0 || throw(ArgumentError("Shell output limits must be positive."))
    settings.timeout_seconds >= 0 || throw(ArgumentError("Set shell.timeout_seconds to zero or a positive number of seconds."))
    settings
end

struct ShellOutput
    text::String
    path::Union{String,Nothing}
    exitcode::Int
    signal::Int
end

struct ShellImage{I<:ImagePage}
    output::ShellOutput
    image::I
end

Base.show(io::IO, output::ShellOutput) = print(io, output.text)
Base.show(io::IO, output::ShellImage) = print(io, tooloutput(output))
tooloutput(output::ShellImage) = join(filter(!isempty, (output.output.text, output.image.note)), "\n\n")
toolstatus(output::ShellImage, call) = toolstatus(output.output, call)
tooloutput(output::ShellOutput) = output.text
toolstatus(output::ShellOutput, call) = success(output) ? (:tool_finished, (;)) : (:tool_failed, (; output.exitcode, output.signal))
Base.success(output::ShellOutput) = iszero(output.exitcode) && iszero(output.signal)

function (shell::ShellTools)(request)
    command = Cmd(Cmd([get(ENV, "SHELL", "/bin/sh"), "-c", request.arguments.command]); dir=shell.root)
    settings = get(request, :shell_settings, ShellSettings())
    timeout = something(get(request.arguments, :timeout, nothing), settings.timeout_seconds)
    timeout isa Real && 0 <= timeout <= typemax(Int) ÷ 1000 || return (; error="Shell timeout must be a nonnegative time in seconds.")
    output = capture(command, settings, timeout)
    preview(output, shell, get(request.arguments, :image, nothing), request)
end

function capture(command, settings::ShellSettings, timeout)
    path, log = mktemp()
    kept = false
    try
        process, expired = shellrun(command, log, iszero(timeout) ? nothing : timeout)
        text, skipped = tail(log, settings)
        kept = skipped > 0
        output = kept ? "$text\n\n[Skipped $skipped bytes. Full output: $path]" : text
        status = expired ? "Command timed out after $timeout seconds." : process.termsignal > 0 ? "Command terminated by signal $(process.termsignal)." : "Command exited with code $(process.exitcode)."
        ShellOutput(success(process) && !expired ? output : isempty(output) ? status : "$output\n\n$status", kept ? path : nothing, expired ? 124 : process.exitcode, process.termsignal)
    finally
        close(log)
        kept || rm(path; force=true)
    end
end

preview(output::ShellOutput, shell, ::Nothing, request) = output
function preview(output::ShellOutput, shell, path::AbstractString, request)
    success(output) || return output
    settings = get(request, :read_settings, ReadSettings())
    files = FileTools(shell.root)
    target = readpath(files, path)
    isfile(target) || return previewerror(output, "Image not found: $path")
    page = files(Val(:read); path=target, limit=0, settings, assets=get(request, :assets, nothing))
    preview(output, page)
end

preview(output::ShellOutput, image::ImagePage) = ShellImage(output, image)
preview(output::ShellOutput, page::TextPage) = previewerror(output, "The requested output is not a supported image.")
preview(output::ShellOutput, failed::NamedTuple) = previewerror(output, failed.error)
previewerror(output::ShellOutput, message) = ShellOutput(join(filter(!isempty, (output.text, message)), "\n\n"), output.path, output.exitcode, output.signal)

shellexec(command, log; wait, errors=log) = run(pipeline(ignorestatus(command); stdin=devnull, stdout=log, stderr=errors); wait)
shellrun(command, log, ::Nothing; errors=log) = (shellexec(command, log; wait=true, errors), false)

function shellrun(command, log, timeout::Real; errors=log)
    process = shellexec(Cmd(command; detach=Sys.isunix()), log; wait=false, errors)
    expired = Ref(false)
    timer = Timer(timeout) do _
        expired[] = process_running(process)
        expired[] && killshell(process, Val(Sys.isunix()))
    end
    try
        wait(process)
    finally
        close(timer)
        process_running(process) && killshell(process, Val(Sys.isunix()))
    end
    process, expired[]
end

killshell(process, ::Val{false}) = kill(process, Base.SIGKILL)
function killshell(process, ::Val{true})
    pid = try
        getpid(process)
    catch error
        process_exited(process) || rethrow()
        nothing
    end
    isnothing(pid) || ccall(:kill, Cint, (Cint, Cint), -pid, Base.SIGKILL)
end

function tail(log::IO, settings::ShellSettings)
    size = position(seekend(log))
    offset = max(0, size - settings.max_bytes)
    seek(log, max(0, offset - 1))
    partial = offset > 0 && read(log, UInt8) != UInt8('\n')
    bytes = read(log, size - offset)
    stop = length(bytes)
    lastline = stop - (stop > 0 && bytes[stop] == UInt8('\n'))
    lines, start = 0, 1
    for index in lastline:-1:1
        lines += bytes[index] == UInt8('\n')
        if lines == settings.max_lines
            start = index + 1
            break
        end
    end
    if partial && start == 1
        newline = findfirst(==(UInt8('\n')), bytes)
        start = isnothing(newline) || newline == stop ? something(findfirst(byte -> byte & 0xc0 != 0x80, bytes), stop + 1) : newline + 1
    end
    utf8(String(bytes[start:stop])), offset + start - 1
end

builtin!(:shell, options -> ShellTools(options.root); name="Shell", description="Run commands in the workspace.", category="Tools",
    tools=(
        shell=ToolSpec(:shell, "Run a shell command from the workspace root. Returns combined stdout and stderr. Set image to view a generated screenshot or render in the same call. When output is truncated, use read on the full log path.", parameters((command=STRINGPROPERTY, timeout=(type="number", description="Time limit in seconds; zero means no timeout"), image=(type="string", description="Path of an output image to view after a successful command")); required=(:command,)), arguments -> Invocation{:shell}(:run, arguments)),
    ))
