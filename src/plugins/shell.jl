struct ShellTools
    root::String
end

workdir(::Any) = nothing
workdir(shell::ShellTools) = abspath(shell.root)

@kwdef struct ShellSettings
    executable::String = DEFAULTS.shell.executable
    max_lines::Int = DEFAULTS.shell.max_lines
    max_bytes::Int = DEFAULTS.shell.max_bytes
    timeout_seconds::Int = DEFAULTS.shell.timeout_seconds
end

shellsettings(settings::ShellSettings) = settings
function shellsettings(values::NamedTuple)
    settings = ShellSettings(; values...)
    min(settings.max_lines, settings.max_bytes) > 0 || throw(ArgumentError("Shell output limits must be positive."))
    settings.timeout_seconds >= 0 || throw(ArgumentError("shell.timeout_seconds must be nonnegative."))
    settings
end

struct ShellOutput
    text::String
    path::Union{String,Nothing}
    exitcode::Int
    signal::Int
end

struct ShellImage{I<:Union{ImagePage,Tuple}}
    output::ShellOutput
    image::I
end

imagepages(result::ShellImage) = imagepages(result.image)
imagepages(page::ImagePage) = (page,)
imagepages(pages::Tuple) = pages
Base.show(io::IO, output::ShellOutput) = print(io, output.text)
Base.show(io::IO, output::ShellImage) = print(io, tooloutput(output))
tooloutput(output::ShellImage) = join(filter(!isempty, (output.output.text, map(page -> page.note, imagepages(output))...)), "\n\n")
toolstatus(output::ShellImage, call) = toolstatus(output.output, call)
tooloutput(output::ShellOutput) = output.text
toolstatus(output::ShellOutput, call) = success(output) ? (:tool_finished, (;)) : (:tool_failed, (; output.exitcode, output.signal))
Base.success(output::ShellOutput) = iszero(output.exitcode) && iszero(output.signal)
Base.success(output::ShellImage) = success(output.output)

function (shell::ShellTools)(request)
    settings = request.run.agent.settings.shell
    command = Cmd(Cmd([settings.executable, "-c", request.arguments.command]); dir=shell.root)
    timeout = something(request.arguments.timeout, settings.timeout_seconds)
    paths = isnothing(request.arguments.images) ? request.arguments.image : request.arguments.images
    timeout isa Real && 0 <= timeout <= typemax(Int) ÷ 1000 ?
        preview(capture(command, settings, timeout), shell, paths, request) :
        (; error="Shell timeout must be nonnegative seconds.")
end

function capture(command, settings::ShellSettings, timeout)
    path, log = mktemp()
    kept = false
    try
        process, expired = shellrun(command, log, iszero(timeout) ? nothing : timeout)
        text, skipped = tail(log, settings)
        kept = skipped > 0
        output = kept ? "$text\n\n[Skipped $skipped bytes. Full output: $path]" : text
        status = expired ? "Timed out after $timeout seconds." : process.termsignal > 0 ? "Terminated by signal $(process.termsignal)." : "Exited with code $(process.exitcode)."
        ShellOutput(success(process) && !expired ? output : isempty(output) ? status : "$output\n\n$status", kept ? path : nothing, expired ? 124 : process.exitcode, process.termsignal)
    finally
        close(log)
        kept || rm(path; force=true)
    end
end

preview(output::ShellOutput, shell, ::Nothing, request) = output
preview(output::ShellOutput, shell, path::AbstractString, request) = qualify(preview(output, imagefile(shell, path, request)))
preview(output::ShellOutput, shell, paths::AbstractVector, request) = qualify(previews(output, shell, paths, request))

qualify(output::ShellOutput) = output
qualify(result::ShellImage) = success(result) ? result :
    ShellImage(previewerror(result.output, "Command failed; attached files may be from an earlier run."), result.image)

function imagefile(shell, path, request)
    settings = request.run.agent.settings.read
    files = FileTools(shell.root)
    target = readpath(files, path)
    isfile(target) ? files(Val(:read); path=target, limit=0, settings, assets=assetsource(request.run.agent.plugins.assets)) : (; error="Image not found: $path")
end

function previews(output, shell, paths, request)
    result = foldl((batch, path) -> preview(batch, imagefile(shell, path, request)), paths; init=ShellImage(output, ()))
    isempty(imagepages(result)) ? result.output : result
end

preview(output::ShellOutput, image::ImagePage) = ShellImage(output, image)
preview(output::ShellOutput, page::TextPage) = previewerror(output, "Output is not a supported image.")
preview(output::ShellOutput, failed::NamedTuple) = previewerror(output, failed.error)
preview(batch::ShellImage, image::ImagePage) = ShellImage(batch.output, (imagepages(batch)..., image))
preview(batch::ShellImage, failure::Union{TextPage,NamedTuple}) = ShellImage(preview(batch.output, failure), batch.image)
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

function killshell(process, ::Val{false})
    kill(process, Base.SIGKILL)
    process
end
function killshell(process, ::Val{true})
    pids = try
        (getpid(process),)
    catch error
        process_exited(process) || rethrow()
        ()
    end
    for pid in pids
        ccall(:kill, Cint, (Cint, Cint), -pid, Base.SIGKILL)
    end
    process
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

component(::Type{ShellTools}, options) = ShellTools(options.root)
componentname(::Type{ShellTools}) = :shell
@kwdef struct RunShell <: Arguments
    command::String
    timeout::Union{Nothing,Int} = nothing
    image::Union{Nothing,String} = nothing
    images::Union{Nothing,Vector{String}} = nothing
end

componenttools(::Type{ShellTools}) = (
    shell=Capability(:shell, :shell, "Run a command at the workspace root (Bash by default, configurable). Return views and their dimensions in the same result with image or images. On failure, existing attachments may be stale. Read the retained log for truncated stdout/stderr. Timeout is seconds; zero disables it.", RunShell; operation=:run),
)
