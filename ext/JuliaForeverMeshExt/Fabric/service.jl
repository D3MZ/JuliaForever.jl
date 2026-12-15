servicename(plan::SSH) = "org.juliaforever.mesh." * bytes2hex(SHA.sha256(plan.config))

function service(plan::SSH{Posix}, script)
    log = quotevalue(plan.config * ".log", plan.system)
    launch = commandline(vcat(juliacommand(plan, script), ["--", plan.config]), plan.system)
    ["cd " * quotevalue(plan.project, plan.system), "nohup $launch >> $log 2>&1 < /dev/null &"]
end

function artifactwriter(::UnixPlatform)
    raw"""
writeartifact() (
    artifact_path=$1
    artifact_mode=$3
    artifact_temporary=$(mktemp "$artifact_path.XXXXXX")
    trap 'rm -f "$artifact_temporary"' EXIT
    printf '%s' "$2" > "$artifact_temporary"
    chmod "$artifact_mode" "$artifact_temporary"
    if [ -e "$artifact_path" ]; then
        cmp -s "$artifact_path" "$artifact_temporary" || { printf '%s\n' 'Service definition differs; explicit reconfiguration is required.' >&2; exit 1; }
    else
        ln "$artifact_temporary" "$artifact_path"
    fi
)
"""
end

artifact(path, content, mode, system::UnixPlatform) = "writeartifact " * quotevalue(path, system) * " " * quotevalue(content, system) * " " * string(mode; base=8)

function launcher(plan::SSH{<:UnixPlatform}, script)
    "#!/bin/sh\nset -eu\ncd " * quotevalue(plan.project, plan.system) * "\nexec " * commandline(vcat(juliacommand(plan, script), ["--", plan.config]), plan.system) * "\n"
end

unitvalue(value) = "\"" * replace(value, "\\" => "\\\\", "\"" => "\\\"", "%" => "%%") * "\""
unitargument(value) = replace(unitvalue(value), "\$" => "\$\$")

function definition(plan::SSH{Linux}, script)
    join(["[Unit]", "Description=JuliaForever peer mesh", "StartLimitIntervalSec=0", "", "[Service]", "Type=exec",
        "ExecStart=/bin/sh " * unitargument(plan.config * ".launch"),
        "Restart=on-failure", "RestartSec=$(plan.restart_seconds)", "StandardOutput=journal", "StandardError=journal", "UMask=0077",
        "", "[Install]", "WantedBy=default.target", ""], "\n")
end

function service(plan::SSH{Linux}, script)
    name = servicename(plan) * ".service"
    commands = [artifactwriter(plan.system), artifact(plan.config * ".launch", launcher(plan, script), 0o700, plan.system),
        "service_directory=\"\${XDG_CONFIG_HOME:-\$HOME/.config}/systemd/user\"", "mkdir -p \"\$service_directory\"",
        "writeartifact \"\$service_directory/$name\" " * quotevalue(definition(plan, script), plan.system) * " 600",
        "systemctl --user daemon-reload", "systemctl --user enable --now " * quotevalue(name, plan.system),
        "systemctl --user show " * quotevalue(name, plan.system) * " --property=Id --property=ActiveState --property=SubState"]
    commands
end

xmlvalue(value) = replace(string(value), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;", '\'' => "&apos;")
xmlstring(value) = "<string>" * xmlvalue(value) * "</string>"

function definition(plan::SSH{MacOS}, script)
    arguments = vcat(juliacommand(plan, script), ["--", plan.config])
    """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key>$(xmlstring(servicename(plan)))
<key>ProgramArguments</key><array>$(join(xmlstring.(arguments)))</array>
<key>WorkingDirectory</key>$(xmlstring(plan.project))
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>$(plan.restart_seconds)</integer>
<key>Umask</key><integer>$(0o077)</integer>
<key>StandardOutPath</key>$(xmlstring(plan.config * ".log"))
<key>StandardErrorPath</key>$(xmlstring(plan.config * ".err"))
</dict></plist>
"""
end

function service(plan::SSH{MacOS}, script)
    name = servicename(plan)
    [artifactwriter(plan.system), "service_directory=\"\$HOME/Library/LaunchAgents\"", "mkdir -p \"\$service_directory\"",
        "writeartifact \"\$service_directory/$name.plist\" " * quotevalue(definition(plan, script), plan.system) * " 600",
        "service_domain=\"gui/\$(id -u)\"", "service_target=\"\$service_domain/$name\"", "launchctl enable \"\$service_target\"",
        "if launchctl print \"\$service_target\" >/dev/null 2>&1; then launchctl kickstart \"\$service_target\"; else launchctl bootstrap \"\$service_domain\" \"\$service_directory/$name.plist\"; fi",
        "launchctl print \"\$service_target\""]
end

function quotevalue(value, ::Val{:windowsargv})
    quoted = replace(value, r"\\*\"" => matched -> repeat("\\", 2length(matched) - 1) * "\"")
    "\"" * replace(quoted, r"\\+$" => matched -> matched * matched) * "\""
end

function launcher(plan::SSH{Windows}, script)
    arguments = commandline(vcat(juliacommand(plan, script)[2:end], ["--", plan.config]), Val(:windowsargv))
    system = plan.system
    invocation = "\$process = Start-Process -FilePath " * quotevalue(plan.executable, system) * " -ArgumentList " * quotevalue(arguments, system) *
        " -WorkingDirectory " * quotevalue(plan.project, system) * " -NoNewWindow -Wait -PassThru -RedirectStandardOutput " * quotevalue(plan.config * ".log", system) *
        " -RedirectStandardError " * quotevalue(plan.config * ".err", system)
    "\$ErrorActionPreference = 'Stop'\n$invocation\nexit \$process.ExitCode\n"
end

function artifactwriter(::Windows)
    raw"""
function WriteArtifact([string]$Path, [string]$Content) {
    if (Test-Path -LiteralPath $Path) {
        if ([System.IO.File]::ReadAllText($Path) -cne $Content) { throw 'Service definition differs; explicit reconfiguration is required.' }
    } else {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew)
        try {
            $security = New-Object System.Security.AccessControl.FileSecurity
            $security.SetAccessRuleProtection($true, $false)
            $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'Allow')
            $security.AddAccessRule($rule)
            Set-Acl -LiteralPath $Path -AclObject $security
            $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Content)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
    }
}
"""
end

function service(plan::SSH{Windows}, script)
    system = plan.system
    name = quotevalue(servicename(plan), system)
    content = launcher(plan, script)
    action = "-NoLogo -NoProfile -NonInteractive -EncodedCommand " * encoded(content)
    [artifactwriter(system), "WriteArtifact " * quotevalue(plan.config * ".launch.ps1", system) * " " * quotevalue(content, system),
        "\$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name",
        "\$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument " * quotevalue(action, system) * " -WorkingDirectory " * quotevalue(plan.project, system),
        "\$trigger = New-ScheduledTaskTrigger -AtLogOn -User \$identity",
        "\$principal = New-ScheduledTaskPrincipal -UserId \$identity -LogonType Interactive -RunLevel Limited",
        "\$settings = New-ScheduledTaskSettingsSet -RestartCount $(plan.restart_attempts) -RestartInterval (New-TimeSpan -Seconds $(plan.restart_seconds)) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries",
        "\$task = New-ScheduledTask -Action \$action -Trigger \$trigger -Principal \$principal -Settings \$settings",
        "Register-ScheduledTask -TaskName $name -InputObject \$task -Force | Out-Null", "Start-ScheduledTask -TaskName $name",
        "Get-ScheduledTask -TaskName $name | Select-Object TaskName, State"]
end
