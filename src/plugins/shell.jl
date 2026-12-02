struct ShellTools
    root::String
end

(shell::ShellTools)(request) = read(Cmd(Cmd([get(ENV, "SHELL", "/bin/sh"), "-c", request.arguments.command]); dir=shell.root), String)
