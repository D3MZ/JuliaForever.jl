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
