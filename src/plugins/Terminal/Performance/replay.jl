struct ReplayScore
    slow_frames::Int
    p95_ns::UInt64
    worst_ns::UInt64
    lagged::Bool
end

ReplayScore(frames::Vector{FrameTiming}, budget) = ReplayScore([max(frame.interval, frame.input) for frame in frames if frame.frame > 1], budget)

function ReplayScore(gaps::Vector{UInt64}, budget)
    isempty(gaps) && return nothing
    runs = accumulate((previous, gap) -> streak(previous, gap, budget), gaps; init=0)
    sorted = sort(gaps)
    lagged = any(sustained, runs) || severe(last(sorted), budget)
    ReplayScore(count(gap -> slower(gap, budget), sorted), sorted[cld(95length(sorted), 100)], last(sorted), lagged)
end

improves(before::ReplayScore, after::ReplayScore) = after.p95_ns < before.p95_ns && after.worst_ns < before.worst_ns
reproduces(::StageStartup, score) = score.lagged
reproduces(::SliceEvents, score) = !iszero(score.slow_frames)
recovers(::StageStartup, before, after) = !after.lagged
recovers(::SliceEvents, before, after) = !after.lagged && after.slow_frames < before.slow_frames

struct ReplayEvidence
    metric::Symbol
    before::ReplayScore
    after::ReplayScore
end

function replayterminal(capture, model, size, fps; capacity=0, options...)
    monitor = performance(model)
    monitor.enabled = false
    captured = Ref{Union{Nothing,ReplayScore}}(nothing)
    input = Base.BufferStream()
    width, height = size
    try
        terminalapp(model; fps, io=devnull, input, tty_size=(cols=width, rows=height), on_incident=nothing, options...,
            on_terminal=t -> begin
                resize!(monitor.frames, max(length(monitor.frames), capacity))
                @async try
                    captured[] = capture(model, monitor, input)
                finally
                    model.quit = true
                end
            end)
    finally
        close(input)
    end
    captured[]
end

function waitframe(monitor, input, frame, fps)
    while isopen(input) && monitor.frame < frame
        sleep(inv(fps))
    end
    isopen(input)
end

function replayintro(load, settings, size, fps; options...)
    intro = appintro(load, settings)
    last = settled(settings) + 1
    replayterminal(intro, size, fps; capacity=last, options...) do model, monitor, input
        waitframe(monitor, input, last, fps) || return nothing
        frames = trace(monitor, IntroFrames, :none, model.tick).frames
        ReplayScore(filter(frame -> frame.frame <= last, frames), monitor.budget)
    end
end

function replayintro(staged::Bool, size, fps)
    mktempdir() do root
        load = () -> apphost(; path=nothing, root, repair=nothing, saved=(web=(enabled=false,), codex=(enabled=false,)))
        replayintro(load, IntroSettings(; boot_after_animation=staged), size, fps)
    end
end

function replaynotices(count, size)
    text = join(fill("Julia Forever", max(1, prod(size) ÷ 80)), " ")
    turn = (UserMessage("Show the transcript."), FinalResponse(text))
    session = Session(:main, Tuple(Iterators.flatten(Iterators.repeated(turn, count))))
    map(1:count) do _
        commit = Commit(:replay, session, turn)
        session = restore(commit)
        Notice(session.id, :replay, :commit, commit)
    end
end

function replaychat(sliced, size, fps, batch)
    count = batch * DEFAULTS.performance.sustained_frames
    notices = replaynotices(count, size)
    terminal = Terminal(identity, Session(:main); slice_events=sliced)
    queue!(terminal, first(notices))
    pre_render!(terminal)
    terminalbuffer(terminal; width=first(size), height=last(size))
    replayterminal(terminal, size, fps; capacity=count + 3) do model, monitor, input
        waitframe(monitor, input, 2, fps) || return nothing
        first = monitor.frame + 1
        foreach(notice -> queue!(model, notice), notices)
        while isopen(input) && isready(model.inbox)
            sleep(inv(fps))
        end
        waitframe(monitor, input, monitor.frame + 1, fps) || return nothing
        frames = filter(frame -> frame.frame >= first, trace(monitor, ChatFrames, :none, 0).frames)
        sum(frame -> frame.notices, frames; init=0) == count ? ReplayScore([frame.prepare for frame in frames if frame.notices > 0], monitor.budget) : nothing
    end
end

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

function replayscore(arguments)
    result = commandoutput(`$(replaycommand(appbinary())) $arguments`)
    score = result === nothing ? nothing : jsoninput(result)
    score === nothing ? nothing : ReplayScore(score.slow_frames, score.p95_ns, score.worst_ns, score.lagged)
end

function replay(action, trace, command, metric, parameters...)
    width, height = trace.size
    fps = 10^9 / trace.budget
    before = replayscore((command, false, width, height, fps, parameters...))
    before !== nothing && reproduces(action, before) || return nothing
    after = replayscore((command, true, width, height, fps, parameters...))
    after !== nothing && recovers(action, before, after) && improves(before, after) ? ReplayEvidence(metric, before, after) : nothing
end

function verify(trace::FrameTrace, action::StageStartup)
    any(frame -> frame.loading && slower(frame.interval, trace.budget), trace.frames) || return nothing
    evidence = replay(action, trace, "--replay-intro", :frame_interval)
    evidence === nothing ? nothing : VerifiedRepair("Stage startup work after the animated intro", "src/defaults.toml",
        "\nboot_after_animation = false\n" => "\nboot_after_animation = true\n", evidence)
end

function verify(trace::FrameTrace, action::SliceEvents)
    count = maximum((frame.notices for frame in trace.frames if frame.phase === ChatFrames && slower(frame.prepare, trace.budget)); init=0)
    count > 1 || return nothing
    evidence = replay(action, trace, "--replay-chat", :notice_processing, count)
    evidence === nothing ? nothing : VerifiedRepair("Time-slice terminal notice processing", "src/defaults.toml",
        "\nslice_events = false\n" => "\nslice_events = true\n", evidence)
end
