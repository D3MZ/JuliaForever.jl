function codexvoicepackages(executable)
    path = realpath(executable)
    bin = dirname(path)
    package = dirname(bin)
    if basename(bin) == "MacOS" && basename(dirname(package)) == "CodexCLI.app"
        (dirname(dirname(package)),)
    elseif endswith(path, ".js")
        platform, suffix = Sys.isapple() ? ("darwin", "apple-darwin") :
            Sys.iswindows() ? ("win32", "pc-windows-msvc") : ("linux", "unknown-linux-musl")
        architecture = Sys.ARCH === :aarch64 ? "arm64" : "x64"
        alias = "codex-$platform-$architecture"
        target = "$(Sys.ARCH)-$suffix"
        (joinpath(package, "node_modules", "@openai", alias, "vendor", target),
            joinpath(dirname(package), alias, "vendor", target), joinpath(package, "vendor", target))
    else
        (package, bin)
    end
end

function codexvoicehost(executable=Sys.which("codex"))
    name = Sys.iswindows() ? "codex-voice-host.exe" : "codex-voice-host"
    packages = executable === nothing ? () : codexvoicepackages(executable)
    directories = (joinpath(package, "codex-resources", "voice") for package in packages)
    paths = ((helper=joinpath(directory, "bin", name), manifest=joinpath(directory, "manifest.json")) for directory in directories)
    available = Iterators.filter(path -> isfile(path.helper) && isfile(path.manifest), paths)
    candidates = ((; path.helper, commit=get(jsoninput(read(path.manifest, String)), :buildCommit, "")) for path in available)
    first(candidates)
end

function codexvoiceenv(env=ENV)
    audio = ("HOME", "USERPROFILE", "SYSTEMROOT", "WINDIR", "APPDATA", "LOCALAPPDATA",
        "TMPDIR", "TMP", "TEMP", "XDG_RUNTIME_DIR", "PULSE_SERVER", "PULSE_COOKIE",
        "PIPEWIRE_REMOTE", "DBUS_SESSION_BUS_ADDRESS", "ALSA_PLUGIN_DIR")
    settings = Dict(key => env[key] for key in audio if haskey(env, key))
    for key in ("GST_PLUGIN_PATH", "GST_PLUGIN_PATH_1_0", "GST_PLUGIN_SYSTEM_PATH", "GST_PLUGIN_SYSTEM_PATH_1_0")
        settings[key] = ""
    end
    merge!(settings, Dict("GST_REGISTRY" => (Sys.iswindows() ? "NUL" : "/dev/null"), "GST_REGISTRY_UPDATE" => "no", "GST_REGISTRY_FORK" => "no"))
end

function voiceexchange(process, request; timeout=20)
    timer = Timer(_ -> killprocess(process), timeout)
    try
        bytes = JSON.json(request)
        write(process, hton(UInt32(ncodeunits(bytes))), bytes)
        flush(process)
        count = Int(ntoh(read(process, UInt32)))
        jsoninput(String(read(process, count)))
    finally
        close(timer)
    end
end

function recordlivevoice(voice, launcher::SessionLauncher{CodexVoice}, update)
    (; helper, commit) = codexvoicehost()
    command = setenv(`$helper`, codexvoiceenv())
    voicecapture(voice, open(pipeline(command; stderr=devnull), "r+")) do process
        active() = !voice.stop[] && process_running(process)
        voiceexchange(process, (type="hello", protocol=1, buildCommit=commit); timeout=30)
        voiceexchange(process, (type="initializeRuntime",); timeout=30)
        offer = voiceexchange(process, (type="startTransport",)).sdp
        function answer(sdp)
            voiceexchange(process, (type="applyAnswer", sdp=sdp))
            voiceexchange(process, (type="openDevices", selection=(;)); timeout=5)
        end
        function ready()
            controls = (microphoneMuted=false, speakerSuppressed=false)
            voiceexchange(process, (type="setAudioControls", controls=controls); timeout=5)
            update(:listening, true)
        end
        launcher(offer, answer, voicecaption(update), ready, active)
        if active()
            voiceexchange(process, (type="close",); timeout=3)
        end
    end
    voice
end
