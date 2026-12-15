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
    selected = iterate(Iterators.filter(candidate -> occursin(r"^[0-9a-f]{40}$", candidate.commit), candidates))
    selected === nothing && throw(CodexError("Install Codex CLI with native voice support, or use live voice in the browser."))
    first(selected)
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

function voiceexchange(process, request, expected; timeout=20)
    timer = Timer(_ -> killprocess(process), timeout)
    try
        bytes = JSON.json(request)
        write(process, hton(UInt32(ncodeunits(bytes))), bytes)
        flush(process)
        count = Int(ntoh(read(process, UInt32)))
        0 < count <= 128 * 1024 || throw(CodexError("Codex returned an invalid response from the audio helper."))
        message = jsoninput(String(read(process, count)))
        message.type == expected || throw(CodexError("Codex audio could not reach the $expected stage."))
        message
    catch error
        error isa Union{CodexError,InterruptException} && rethrow()
        throw(CodexError("Codex audio stopped during $(request.type). Check audio devices and Codex CLI."))
    finally
        close(timer)
    end
end

function recordlivevoice(voice, launcher::SessionLauncher{CodexVoice}, update)
    (; helper, commit) = codexvoicehost()
    command = setenv(`$helper`, codexvoiceenv())
    process = open(pipeline(ignorestatus(command); stderr=devnull), "r+")
    timer = Timer(_ -> voice.stop[] && killprocess(process), 0.05; interval=0.05)
    active() = !voice.stop[] && process_running(process)
    try
        voiceexchange(process, (type="hello", protocol=1, buildCommit=commit), "ready"; timeout=30)
        voiceexchange(process, (type="initializeRuntime",), "runtimeReady"; timeout=30)
        offer = voiceexchange(process, (type="startTransport",), "offer").sdp
        function answer(sdp)
            voiceexchange(process, (type="applyAnswer", sdp=sdp), "transportReady")
            voiceexchange(process, (type="openDevices", selection=(;)), "devicesOpened"; timeout=5)
        end
        function ready()
            controls = (microphoneMuted=false, speakerSuppressed=false)
            voiceexchange(process, (type="setAudioControls", controls=controls), "audioControlsApplied"; timeout=5)
            update(:listening, true)
        end
        launcher(offer, answer, (role, text) -> update(:caption, "$role: $text"), ready, active)
        if active()
            voiceexchange(process, (type="close",), "closed"; timeout=3)
        elseif !voice.stop[]
            throw(CodexError("Codex audio stopped. Check your microphone and speakers."))
        end
    finally
        close(timer)
        killprocess(process)
        close(process)
    end
    voice
end
