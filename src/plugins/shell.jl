struct ShellTools
    root::String
end

function (shell::ShellTools)(request)
    command = Cmd(Cmd([get(ENV, "SHELL", "/bin/sh"), "-c", request.arguments.command]); dir=shell.root)
    errors = Pipe()
    try
        open(pipeline(ignorestatus(command); stderr=errors), "r") do process
            close(errors.in)
            reader = Threads.@spawn read(errors, String)
            stdout = read(process, String)
            stderr = fetch(reader)
            success(process) ? stdout : (; error="Shell command failed", exitcode=process.exitcode, signal=process.termsignal, stdout, stderr)
        end
    finally
        close(errors)
    end
end

builtin!(:shell, options -> ShellTools(options.root); name="Shell", description="Run commands in the workspace.", category="Tools",
    tools=(
        shell=ToolSpec(:shell, "Run a shell command in the workspace.", parameters((command=STRINGPROPERTY,)), arguments -> Invocation{:shell}(:run, arguments)),
    ))
