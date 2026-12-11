@enum RenderPhase IntroFrames ChatFrames InlineFrames

struct StageStartup <: RepairAction end
struct SliceEvents <: RepairAction end
struct BufferInline <: RepairAction end
struct HoldInline <: RepairAction end
recipe(::StageStartup) = "Defer host construction and terminal capability probes until the splash animation settles."
recipe(::SliceEvents) = "Time-slice notice processing to leave part of each frame for input and painting. Choose this for expensive notice processing, not slow drawing or I/O."
recipe(::BufferInline) = "Draw cell animations into independent buffers off the UI thread."
recipe(::HoldInline) = "Hold the last good frame when the animation cannot safely run in parallel."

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
    notices::Int
    loading::Bool
end

struct FrameTrace <: Incident
    phase::RenderPhase
    figure::Symbol
    stage::Symbol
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
    notices::Int
    streak::Int
    sustained_frames::Int
    reported::Set{Tuple{RenderPhase,Symbol}}
    pending::Vector{FrameTrace}
    sink::Union{Nothing,Function,RepairSink}
    enabled::Bool
    slice_events::Bool
    advice::Union{Nothing,Channel{RepairAction}}
end

function Performance(slice_events=DEFAULTS.terminal.slice_events)
    Performance(0, FrameTiming[], 0, IntroFrames, (0, 0), 0, 0, 0, 0, 0, 0, 0, 0, 0,
        DEFAULTS.performance.sustained_frames, Set{Tuple{RenderPhase,Symbol}}(), FrameTrace[], nothing, true, slice_events, nothing)
end

performance(model) = nothing
incidents(::Nothing) = nothing
incidents(monitor::Performance) = monitor.sink
watch!(::Nothing, fps, sink) = nothing
function watch!(monitor::Performance, fps, sink)
    monitor.budget = round(UInt64, 10^9 / fps)
    options = repairoptions(sink)
    monitor.sustained_frames = options.sustained_frames
    resize!(monitor.frames, min(ceil(Int, fps), options.trace_frames))
    monitor.frame = monitor.sent = monitor.finish = monitor.input = monitor.streak = 0
    empty!(monitor.reported)
    empty!(monitor.pending)
    monitor.advice = nothing
    monitor.sink = sink
    nothing
end

function prepare!(monitor::Performance, phase::RenderPhase)
    monitor.start = time_ns()
    monitor.inline = monitor.notices = 0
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
sustained(streak, frames=DEFAULTS.performance.sustained_frames) = streak >= frames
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
        sent - monitor.output, iszero(recent) || iszero(prior) ? zero(sent) : recent - prior, input, monitor.inline, monitor.notices, loading)
    monitor.frames[frameindex(monitor, frame.frame)] = frame
    frame
end

function trace(monitor::Performance, phase, figure, tick; stage=:replay, trigger=:replay, current=nothing)
    last = monitor.frame
    first = max(1, last - length(monitor.frames) + 1)
    frames = [monitor.frames[frameindex(monitor, frame)] for frame in first:last]
    current === nothing || push!(frames, current)
    FrameTrace(phase, figure, stage, trigger, monitor.budget, monitor.size, tick, frames)
end

function send!(monitor::Performance, trace::FrameTrace)
    sink = monitor.sink
    if sink === nothing && trace.phase === IntroFrames
        push!(monitor.pending, trace)
    end
    incident!(sink, trace)
end

function deliver!(monitor::Performance, sink)
    monitor.sink = sink
    monitor.sustained_frames = repairoptions(sink).sustained_frames
    for incident in monitor.pending
        send!(monitor, incident)
    end
    empty!(monitor.pending)
    nothing
end

function framestage(frame, budget)
    times = (frame.prepare, frame.view, frame.output, frame.previous_finish)
    index = argmax(times)
    times[index] > budget ? (:prepare, :draw, :output, :post)[index] : :schedule
end

function observe!(monitor::Performance, tick=0; loading=false)
    frame = sample!(monitor, time_ns(), loading)
    inline = frame.inline > monitor.budget && 2frame.inline >= frame.view
    latency = max(frame.interval, frame.input)
    monitor.streak = inline ? 0 : streak(monitor.streak, latency, monitor.budget)
    stalled = severe(latency, monitor.budget)
    detected = monitor.enabled && !inline && (stalled || sustained(monitor.streak, monitor.sustained_frames))
    if detected
        stage = framestage(frame, monitor.budget)
        key = (frame.phase, stage)
        if key ∉ monitor.reported
            push!(monitor.reported, key)
            response = send!(monitor, trace(monitor, frame.phase, :none, tick; stage, trigger=stalled ? :stall : :sustained))
            frame.phase === ChatFrames && stage === :prepare && (monitor.advice = response)
        end
    end
    detected
end

function applyadvice!(monitor::Performance)
    answer = advice(monitor.advice)
    if answer !== nothing
        answer isa SliceEvents && (monitor.slice_events = true)
        monitor.advice = nothing
    end
end

function observe!(monitor::Performance, duration::UInt64, figure, previous)
    monitor.inline += duration
    count = streak(previous, duration, monitor.budget)
    stalled = severe(duration, monitor.budget)
    if monitor.enabled && (stalled || sustained(count, monitor.sustained_frames))
        mark = FrameTiming(monitor.frame + 1, InlineFrames, 0, 0, 0, 0, 0, 0, duration, 0, false)
        return count, send!(monitor, trace(monitor, InlineFrames, figure, 0; stage=:draw, trigger=stalled ? :stall : :sustained, current=mark)), true
    end
    count, nothing, false
end

phase(::Val{IntroFrames}) = :intro
phase(::Val{ChatFrames}) = :chat
phase(::Val{InlineFrames}) = :inline
phase(value::RenderPhase) = phase(Val(value))

signature(trace::FrameTrace) = (phase(trace.phase), trace.figure === :none ? :frames : trace.figure, trace.stage)
incidenttitle(trace::FrameTrace) = "JF $(phase(trace.phase)) frame $(trace.trigger) during $(trace.stage)"
sessiononly(trace::FrameTrace) = trace.phase === InlineFrames
repairmenu(trace::FrameTrace) = repairmenu(trace, Val(trace.phase))
repairmenu(trace, ::Val{IntroFrames}) = any(frame -> frame.loading, trace.frames) ? (StageStartup(),) : ()
repairmenu(trace, ::Val{ChatFrames}) = trace.stage === :prepare && any(frame -> frame.phase === ChatFrames && frame.notices > 1 && frame.prepare > trace.budget, trace.frames) ? (SliceEvents(),) : ()
repairmenu(trace, ::Val{InlineFrames}) = trace.figure === :cells ? (BufferInline(), HoldInline()) : (HoldInline(),)

function tracedata(trace::FrameTrace)
    frames = map(trace.frames) do frame
        (; frame.frame, phase=phase(frame.phase), interval_ns=frame.interval, prepare_ns=frame.prepare, view_ns=frame.view,
            output_ns=frame.output, previous_post_ns=frame.previous_finish, input_to_output_ns=frame.input, inline_ns=frame.inline, frame.notices, host_loading=frame.loading)
    end
    (; tachikoma=string(Base.pkgversion(Tachikoma)), component=:terminal, phase=phase(trace.phase), trace.figure, trace.stage, trace.trigger, trace.tick,
        cols=first(trace.size), rows=last(trace.size), frame_budget_ns=trace.budget, frames)
end
