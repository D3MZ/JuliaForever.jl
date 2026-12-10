@enum RenderPhase IntroFrames ChatFrames InlineFrames
@enum RepairAction ReportOnly StageStartup BufferInline HoldInline

struct FrameTiming
    frame::Int
    phase::RenderPhase
    interval::UInt64
    prepare::UInt64
    view::UInt64
    output::UInt64
    previous_finish::UInt64
    input::UInt64
    inline::UInt64
    loading::Bool
end

struct FrameTrace
    phase::RenderPhase
    figure::Symbol
    trigger::Symbol
    budget::UInt64
    size::Tuple{Int,Int}
    tick::Int
    frames::Vector{FrameTiming}
end

mutable struct Performance
    budget::UInt64
    frames::Vector{FrameTiming}
    frame::Int
    phase::RenderPhase
    size::Tuple{Int,Int}
    start::UInt64
    view::UInt64
    output::UInt64
    sent::UInt64
    finish::UInt64
    input::UInt64
    inline::UInt64
    streak::Int
    reported::Set{RenderPhase}
    pending::Vector{FrameTrace}
    sink::Union{Nothing,Function}
    enabled::Bool
end

function Performance()
    Performance(0, FrameTiming[], 0, IntroFrames, (0, 0), 0, 0, 0, 0, 0, 0, 0, 0, Set{RenderPhase}(), FrameTrace[], nothing, true)
end

performance(model) = nothing
watch!(::Nothing, fps, sink) = nothing
function watch!(monitor::Performance, fps, sink)
    monitor.budget = round(UInt64, 10^9 / fps)
    resize!(monitor.frames, ceil(Int, fps))
    monitor.frame = monitor.sent = monitor.finish = monitor.input = monitor.streak = 0
    empty!(monitor.reported)
    empty!(monitor.pending)
    monitor.sink = sink
    nothing
end

function prepare!(monitor::Performance, phase::RenderPhase)
    monitor.start = time_ns()
    monitor.inline = 0
    if monitor.phase !== phase
        monitor.phase = phase
        monitor.streak = 0
        monitor.sent = monitor.finish = 0
    end
    nothing
end

function drawperf!(draw, monitor::Performance, area)
    monitor.size = (area.width, area.height)
    monitor.view = time_ns()
    result = draw()
    monitor.output = time_ns()
    result
end

frameindex(monitor, frame) = mod1(frame, length(monitor.frames))
slower(interval, budget) = interval > 2budget
severe(interval, budget) = interval > 4budget
sustained(streak) = streak >= 3
streak(previous, interval, budget) = slower(interval, budget) ? previous + 1 : 0

function input!(monitor::Performance)
    iszero(monitor.input) && (monitor.input = time_ns())
    nothing
end

function sample!(monitor::Performance, sent, loading)
    monitor.frame += 1
    prior = monitor.sent
    monitor.sent = sent
    recent = monitor.finish
    interval = iszero(prior) ? sent - monitor.start : sent - prior
    input = iszero(monitor.input) ? zero(sent) : sent - monitor.input
    monitor.input = 0
    frame = FrameTiming(monitor.frame, monitor.phase, interval, monitor.view - monitor.start, monitor.output - monitor.view,
        sent - monitor.output, iszero(recent) || iszero(prior) ? zero(sent) : recent - prior, input, monitor.inline, loading)
    monitor.frames[frameindex(monitor, frame.frame)] = frame
    frame
end

function trace(monitor::Performance, phase, figure, tick; trigger=:replay, current=nothing)
    last = monitor.frame
    first = max(1, last - length(monitor.frames) + 1)
    frames = [monitor.frames[frameindex(monitor, frame)] for frame in first:last]
    current === nothing || push!(frames, current)
    FrameTrace(phase, figure, trigger, monitor.budget, monitor.size, tick, frames)
end

function send!(monitor::Performance, trace::FrameTrace)
    sink = monitor.sink
    if sink !== nothing
        Threads.@spawn Base.invokelatest(sink, trace)
    elseif trace.phase !== InlineFrames
        push!(monitor.pending, trace)
        nothing
    end
end

function deliver!(monitor::Performance, sink)
    monitor.sink = sink
    for incident in monitor.pending
        send!(monitor, incident)
    end
    empty!(monitor.pending)
    nothing
end

function observe!(monitor::Performance, tick=0; loading=false)
    frame = sample!(monitor, time_ns(), loading)
    inline = frame.inline > monitor.budget && 2frame.inline >= frame.view
    monitor.streak = inline ? 0 : streak(monitor.streak, frame.interval, monitor.budget)
    # Ignore an isolated scheduling wobble and do not file inline work as a harness regression.
    stalled = severe(frame.interval, monitor.budget)
    detected = monitor.enabled && !inline && (stalled || sustained(monitor.streak))
    if detected && frame.phase ∉ monitor.reported
        push!(monitor.reported, frame.phase)
        send!(monitor, trace(monitor, frame.phase, :none, tick; trigger=stalled ? :stall : :sustained))
    end
    detected
end

function observe!(monitor::Performance, duration::UInt64, figure, previous)
    monitor.inline += duration
    count = streak(previous, duration, monitor.budget)
    stalled = severe(duration, monitor.budget)
    if monitor.enabled && (stalled || sustained(count))
        mark = FrameTiming(monitor.frame + 1, InlineFrames, 0, 0, 0, 0, 0, 0, duration, false)
        return count, send!(monitor, trace(monitor, InlineFrames, figure, 0; trigger=stalled ? :stall : :sustained, current=mark)), true
    end
    count, nothing, false
end

phase(::Val{IntroFrames}) = :intro
phase(::Val{ChatFrames}) = :chat
phase(::Val{InlineFrames}) = :inline
phase(value::RenderPhase) = phase(Val(value))

function tracejson(trace::FrameTrace, revision)
    frames = map(trace.frames) do frame
        (; frame.frame, phase=phase(frame.phase), interval_ns=frame.interval, prepare_ns=frame.prepare, view_ns=frame.view,
            output_ns=frame.output, previous_post_ns=frame.previous_finish, input_to_output_ns=frame.input, inline_ns=frame.inline, host_loading=frame.loading)
    end
    JSON.json((; schema=1, revision, julia=string(VERSION), tachikoma=string(Base.pkgversion(Tachikoma)),
        os=string(Sys.KERNEL), arch=string(Sys.ARCH), phase=phase(trace.phase), trace.figure, trace.trigger, trace.tick,
        cols=first(trace.size), rows=last(trace.size), frame_budget_ns=trace.budget, frames))
end
