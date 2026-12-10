struct ShellTools
    root::String
end

Base.@kwdef struct ShellSettings
    max_lines::Int = 2000
    max_bytes::Int = 50 * 1024
end

shellsettings(settings::ShellSettings) = settings
function shellsettings(values::NamedTuple)
    settings = ShellSettings(; values...)
    min(settings.max_lines, settings.max_bytes) > 0 || throw(ArgumentError("Shell output limits must be positive."))
    settings
end

struct ShellOutput
    text::String
    path::Union{String,Nothing}
    exitcode::Int
    signal::Int
end

Base.show(io::IO, output::ShellOutput) = print(io, output.text)
tooloutput(output::ShellOutput) = output.text
toolstatus(output::ShellOutput, call) = success(output) ? (:tool_finished, (;)) : (:tool_failed, (; output.exitcode, output.signal))
Base.success(output::ShellOutput) = iszero(output.exitcode) && iszero(output.signal)

function (shell::ShellTools)(request)
    command = Cmd(Cmd([get(ENV, "SHELL", "/bin/sh"), "-c", request.arguments.command]); dir=shell.root)
    settings = get(request, :shell_settings, ShellSettings())
    path, log = mktemp()
    kept = false
    try
        process = run(pipeline(ignorestatus(command); stdin=devnull, stdout=log, stderr=log))
        text, skipped = tail(log, settings)
        kept = skipped > 0
        output = kept ? "$text\n\n[Skipped $skipped bytes. Full output: $path]" : text
        status = process.termsignal > 0 ? "Command terminated by signal $(process.termsignal)." : "Command exited with code $(process.exitcode)."
        ShellOutput(success(process) ? output : isempty(output) ? status : "$output\n\n$status", kept ? path : nothing, process.exitcode, process.termsignal)
    finally
        close(log)
        kept || rm(path; force=true)
    end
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
