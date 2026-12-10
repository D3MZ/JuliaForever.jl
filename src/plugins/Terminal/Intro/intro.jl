@kwdef struct IntroSettings
    enabled::Bool = DEFAULTS.intro.enabled
    motion::Bool = DEFAULTS.intro.motion
    boot_after_animation::Bool = DEFAULTS.intro.boot_after_animation
    hit_frames::Int = DEFAULTS.intro.hit_frames
    hold_frames::Int = DEFAULTS.intro.hold_frames
    recoil_frames::Int = DEFAULTS.intro.recoil_frames
    prompt_on_frames::Int = DEFAULTS.intro.prompt_on_frames
    prompt_off_frames::Int = DEFAULTS.intro.prompt_off_frames
    confirm_frames::Int = DEFAULTS.intro.confirm_frames
end

introsettings(options) = introsettings(IntroSettings(; options...))
function introsettings(settings::IntroSettings)
    settings.hit_frames >= 2 && min(settings.hold_frames, settings.recoil_frames, settings.prompt_on_frames) >= 1 && min(settings.prompt_off_frames, settings.confirm_frames) >= 0 || throw(ArgumentError("Set intro.hit_frames ≥ 2; hold_frames, recoil_frames, and prompt_on_frames ≥ 1; prompt_off_frames and confirm_frames ≥ 0."))
    settings
end

settled(settings::IntroSettings) = settings.hit_frames + settings.hold_frames - 1 + settings.recoil_frames

include("art.jl")
include("prompt.jl")

struct IntroReady
    tick::Int
end

struct IntroStarted
    tick::Int
    key::Union{Nothing,Tuple{Symbol,Char}}
end

mutable struct Intro{F,A} <: Tachikoma.Model
    load::F
    art::A
    prompt::StartPrompt
    motion::Bool
    tick::Int
    painted::Int
    performance::Performance
    loading::Union{Nothing,Task}
    phase::Union{Nothing,IntroReady,IntroStarted}
    terminal::Union{Nothing,Tachikoma.Terminal}
    reports::Union{Nothing,Set{Symbol}}
    rawcapture::Bool
    pasting::Bool
    quit::Bool
    wake::Base.RefValue{Function}
end

function Intro(load, settings::IntroSettings)
    Intro(load, Overprint(settings), StartPrompt("PRESS ANY KEY TO START"), settings.motion && Tachikoma.animations_enabled(),
        0, -1, Performance(), nothing, nothing, nothing, nothing, false, false, false, Ref{Function}(Returns(nothing)))
end

function Tachikoma.init!(intro::Intro, terminal::Tachikoma.Terminal)
    captureinput!(intro, terminal)
    flush(terminal.io)
end

performance(intro::Intro) = intro.performance
Tachikoma.set_wake!(intro::Intro, wake::Function) = (intro.wake[] = wake)
Tachikoma.handle_all_key_actions(::Intro) = true
booted(intro) = booted(intro, intro.phase)
booted(intro, ::Nothing) = nothing
booted(intro, ::Union{IntroReady,IntroStarted}) = fetch(intro.loading)::Terminal
Tachikoma.task_queue(intro::Intro) = intro.phase === nothing ? nothing : Tachikoma.task_queue(booted(intro))
Tachikoma.should_quit(intro::Intro) = intro.quit || quitchat(booted(intro))
quitchat(::Nothing) = false
quitchat(terminal::Terminal) = Tachikoma.should_quit(terminal)
Tachikoma.has_pending_output(intro::Intro) = intro.phase isa IntroStarted && Tachikoma.has_pending_output(booted(intro))

function Tachikoma.cleanup!(intro::Intro)
    restoreinput!(intro)
    loading = intro.loading
    if intro.phase === nothing && loading !== nothing
        # The terminal has been restored; don't exit Julia with its boot task still running.
        wait(loading; throw=false)
    end
    closechat!(booted(intro))
end

closechat!(::Nothing) = nothing
function closechat!(model::Terminal)
    try
        Tachikoma.cleanup!(model)
    finally
        stopweb!(model.web)
    end
end

Tachikoma.pre_render!(intro::Intro) = prepare!(intro, intro.phase)
function prepare!(intro, state::Union{Nothing,IntroReady})
    prepare!(intro.performance, IntroFrames)
    state === nothing ? resizeterminal!(intro.reports, intro.terminal) : pump!(booted(intro, state))
end
prepare!(intro, state::IntroStarted) = Tachikoma.pre_render!(booted(intro, state))

Tachikoma.post_render!(intro::Intro) = finish!(intro, intro.phase)
finish!(intro, state::IntroStarted) = Tachikoma.post_render!(booted(intro, state))
function finish!(intro, state::Union{Nothing,IntroReady})
    monitor = intro.performance
    loading = state === nothing && intro.loading !== nothing
    stalled = !iszero(monitor.budget) && observe!(monitor, intro.tick - 1; loading)
    stalled && recover!(intro)
    state === nothing && !intro.quit && boot!(intro, intro.loading)
    monitor.finish = time_ns()
    nothing
end

function recover!(intro)
    monitor = intro.performance
    # Advance an animation that is already on screen rather than playing
    # missed frames back-to-back. Keep its final pose even after a stall.
    if intro.motion && 1 < intro.tick <= settled(intro.art.settings)
        elapsed = monitor.frames[frameindex(monitor, monitor.frame)].interval
        intro.tick = min(settled(intro.art.settings), intro.tick + Int(elapsed ÷ monitor.budget) - 1)
    end
    nothing
end

function starting(intro)
    staged = intro.art.settings.boot_after_animation || IntroFrames in intro.performance.reported
    !staged || !intro.motion || intro.tick > settled(intro.art.settings)
end

function boot!(intro, ::Nothing)
    if starting(intro)
        # Only publish the model on the UI thread. Probes are unnecessary for the splash.
        probe!(intro.reports, intro.terminal)
        load = intro.load
        intro.loading = Threads.@spawn Base.invokelatest(load)
    end
    nothing
end

function boot!(intro, loading::Task)
    istaskdone(loading) && mount!(intro, fetch(loading))
    nothing
end

function mount!(intro, model::Terminal)
    model.terminal, model.reports, model.rawcapture = intro.terminal, intro.reports, intro.rawcapture
    model.performance = intro.performance
    sink = repairsink(model)
    model.performance.sink === nothing && sink !== nothing && deliver!(model.performance, sink)
    Tachikoma.set_wake!(model, intro.wake[])
    startterminal!(model, model.terminal)
    intro.terminal = nothing
    intro.phase = IntroReady(max(intro.tick, intro.motion ? settled(intro.art.settings) : 0))
    startweb!(model.web, model)
    nothing
end

Tachikoma.update!(intro::Intro, event::Tachikoma.TaskEvent) = relay!(booted(intro), event)
Tachikoma.update!(intro::Intro, event::Tachikoma.MouseEvent) = intro.phase isa IntroStarted && relay!(booted(intro), event)
relay!(::Nothing, event) = nothing
relay!(model::Terminal, event) = Tachikoma.update!(model, event)

function Tachikoma.update!(intro::Intro, event::Tachikoma.KeyEvent)
    input!(intro.performance)
    press!(intro, intro.phase, event)
end
terminaldriver(intro, ::Nothing) = intro.terminal
terminaldriver(intro, state::IntroReady) = booted(intro, state).terminal
startable(intro, ::Nothing) = false
startable(intro, state::IntroReady) = intro.tick > state.tick
keyid(event) = (event.key, event.char)

function press!(intro, state::Union{Nothing,IntroReady}, event)
    terminal = terminaldriver(intro, state)
    raw = rawinput(terminal)
    if intro.pasting || raw == PASTE_START
        intro.pasting = raw != PASTE_END
    elseif event.action !== Tachikoma.key_release && !acceptreport!(intro.reports, terminal, raw)
        key = keyevent(event, raw)
        if key.key === :ctrl_c
            intro.quit = true
        elseif !intro.quit && key.action === Tachikoma.key_press && key.key !== :unknown && startable(intro, state)
            intro.phase = IntroStarted(intro.tick, keyid(event))
        end
    end
    nothing
end

function press!(intro, state::IntroStarted, event)
    model = booted(intro, state)
    if keyid(event) === state.key
        key = keyevent(event, rawinput(model.terminal))
        if key.action === Tachikoma.key_release
            intro.phase = IntroStarted(state.tick, nothing)
        elseif key.action === Tachikoma.key_press && intro.tick > state.tick
            intro.phase = IntroStarted(state.tick, nothing)
            Tachikoma.update!(model, event)
        end
    elseif event.action !== Tachikoma.key_release
        if state.key !== nothing && !model.terminal.kitty_keyboard
            intro.phase = IntroStarted(state.tick, nothing)
        end
        Tachikoma.update!(model, event)
    end
    nothing
end

function Tachikoma.view(intro::Intro, frame::Tachikoma.Frame)
    state = intro.phase
    if state isa IntroStarted
        draw!(intro, frame, state)
        intro.performance.output = time_ns()
    else
        drawperf!(intro.performance, frame.area) do
            draw!(intro, frame, state)
        end
    end
    intro.tick += 1
    nothing
end

function splash!(intro, frame)
    last = settled(intro.art.settings)
    tick = intro.motion ? min(intro.tick, last) : last
    if tick != intro.painted
        paint!(intro.art, tick)
        intro.painted = tick
    end
    blit!(frame, intro.art)
end

draw!(intro, frame, ::Nothing) = splash!(intro, frame)
function draw!(intro, frame, state::IntroReady)
    splash!(intro, frame)
    (; prompt_on_frames, prompt_off_frames) = intro.art.settings
    age = intro.tick - state.tick
    if age >= 0 && (!intro.motion || mod(age, prompt_on_frames + prompt_off_frames) < prompt_on_frames)
        overlay!(frame, intro.prompt, intro.art.palette)
    end
    nothing
end

function draw!(intro, frame, state::IntroStarted)
    Tachikoma.view(booted(intro, state), frame)
    age = intro.tick - state.tick
    duration = intro.art.settings.confirm_frames
    intro.motion && age < duration && flash!(frame, age, duration)
    nothing
end
