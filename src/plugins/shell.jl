struct ShellTools
    root::String
end

workdir(::Any) = nothing
workdir(shell::ShellTools) = abspath(shell.root)

@settings ShellSettings shell(executable, max_lines, max_bytes, timeout_seconds)

shellsettings(settings::ShellSettings) = settings
shellsettings(values::NamedTuple) = ShellSettings(; values...)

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
    preview(capture(command, settings, timeout), shell, paths, request)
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
preview(output::ShellOutput, shell, path::AbstractString, request) = preview(output, imagefile(shell, path, request))
preview(output::ShellOutput, shell, paths::AbstractVector, request) = previews(output, shell, paths, request)

function imagefile(shell, path, request)
    settings = request.run.agent.settings.read
    files = FileTools(shell.root)
    target = readpath(files, path)
    files(Val(:read); path=target, limit=0, settings, assets=assetsource(get(request.run.agent.plugins, :assets, nothing)))
end

function previews(output, shell, paths, request)
    result = foldl((batch, path) -> preview(batch, imagefile(shell, path, request)), paths; init=ShellImage(output, ()))
    isempty(imagepages(result)) ? result.output : result
end

preview(output::ShellOutput, image::ImagePage) = ShellImage(output, image)
preview(batch::ShellImage, image::ImagePage) = ShellImage(batch.output, (imagepages(batch)..., image))

shellexec(command, log) = run(pipeline(command; stdin=devnull, stdout=log, stderr=log); wait=false)
function shellrun(command, log, ::Nothing)
    process = shellexec(command, log)
    wait(process)
    process, false
end

function shellrun(command, log, timeout::Real)
    process = shellexec(Cmd(command; detach=Sys.isunix()), log)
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
    ccall(:kill, Cint, (Cint, Cint), -getpid(process), Base.SIGKILL)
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
    lines = 0
    index = lastline
    while index > 0 && lines < settings.max_lines
        lines += bytes[index] == UInt8('\n')
        index -= 1
    end
    start = lines == settings.max_lines ? index + 2 : 1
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

componenttools(::Type{ShellTools}) = capabilities(
    Capability(:shell, :shell, "Run a command at the workspace root (Bash by default, configurable). Return views and their dimensions in the same result with image or images. On failure, existing attachments may be stale. Read the retained log for truncated stdout/stderr. Timeout is seconds; zero disables it.", RunShell; operation=:run),
)
