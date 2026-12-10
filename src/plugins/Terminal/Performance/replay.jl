struct StartupScore
    slow_frames::Int
    p95_ns::UInt64
    worst_ns::UInt64
    lagged::Bool
end

function StartupScore(frames, budget)
    gaps = [frame.interval for frame in frames if frame.frame > 1]
    runs = accumulate((previous, interval) -> streak(previous, interval, budget), gaps; init=0)
    lagged = any(sustained, runs) || any(gap -> severe(gap, budget), gaps)
    sort!(gaps)
    isempty(gaps) ? nothing : StartupScore(count(gap -> slower(gap, budget), gaps), gaps[cld(95length(gaps), 100)], last(gaps), lagged)
end

wins(before::StartupScore, after::StartupScore) = before.lagged && iszero(after.slow_frames)

struct StartupEvidence
    before::StartupScore
    after::StartupScore
end

function replayintro(load, settings, size, fps; options...)
    intro = appintro(load, settings)
    monitor = intro.performance
    monitor.enabled = false
    captured = Ref{Union{Nothing,Vector{FrameTiming}}}(nothing)
    input = Base.BufferStream()
    width, height = size
    frames = settled(settings) + 1
    try
        terminalapp(intro; fps, io=devnull, input, tty_size=(cols=width, rows=height), on_incident=nothing, options...,
            on_terminal=t -> @async begin
                while isopen(input) && monitor.frame < frames
                    sleep(inv(fps))
                end
                if isopen(input)
                    captured[] = trace(monitor, IntroFrames, :none, intro.tick).frames
                    intro.quit = true
                end
            end)
    finally
        close(input)
    end
    history = captured[]
    history === nothing ? nothing : StartupScore(filter(frame -> frame.frame <= frames, history), monitor.budget)
end

function replayintro(staged::Bool, size, fps)
    mktempdir() do root
        load = () -> apphost(; path=nothing, root, saved=(web=(enabled=false,), codex=(enabled=false,)))
        replayintro(load, IntroSettings(; boot_after_animation=staged), size, fps)
    end
end

packagepath() = normpath(joinpath(@__DIR__, "..", "..", "..", ".."))
function appbinary()
    file = joinpath(Sys.BINDIR, Sys.iswindows() ? "juliaforever.exe" : "juliaforever")
    isfile(file) ? file : nothing
end

replaycommand(file) = `$file`
function replaycommand(::Nothing)
    root = packagepath()
    threads = "$(Threads.nthreads(:default)),$(Threads.nthreads(:interactive))"
    `$(Base.julia_cmd()) --startup-file=no --threads=$threads --project=$root $(joinpath(root, "bin", "juliaforever.jl"))`
end

# Process/control I/O stays outside the renderer. Replays run in separate fresh
# processes so a warmed second run cannot be mistaken for a fix.
function commandoutput(command)
    mktemp() do path, log
        process, expired = shellrun(command, log, DEFAULTS.responses.read_idle_timeout_seconds; errors=devnull)
        !expired && success(process) ? read(path, String) : nothing
    end
end

function replayprocess(trace, staged)
    width, height = trace.size
    fps = 10^9 / trace.budget
    result = commandoutput(`$(replaycommand(appbinary())) --replay-intro $staged $width $height $fps`)
    score = result === nothing ? nothing : jsoninput(result)
    score === nothing ? nothing : StartupScore(score.slow_frames, score.p95_ns, score.worst_ns, score.lagged)
end

function verify(trace::FrameTrace)
    any(frame -> frame.loading && slower(frame.interval, trace.budget), trace.frames) || return nothing
    before = replayprocess(trace, false)
    before === nothing && return nothing
    before.lagged || return nothing
    after = replayprocess(trace, true)
    after !== nothing && wins(before, after) ? StartupEvidence(before, after) : nothing
end
