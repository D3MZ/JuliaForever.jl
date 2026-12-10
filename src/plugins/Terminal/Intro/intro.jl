@kwdef struct IntroSettings
    enabled::Bool = DEFAULTS.intro.enabled
    motion::Bool = DEFAULTS.intro.motion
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
    loading::Union{Nothing,Task}
    phase::Union{Nothing,IntroReady,IntroStarted}
    terminal::Union{Nothing,Tachikoma.Terminal}
    reports::Union{Nothing,Set{Symbol}}
    rawcapture::Bool
    pasting::Bool
    quit::Bool
    wake::RefValue{Function}
end

Intro(load, settings::IntroSettings) = Intro(load, Overprint(settings), StartPrompt("PRESS ANY KEY TO START"), settings.motion && animations_enabled(), 0, nothing, nothing, nothing, nothing, false, false, false, Ref{Function}(Returns(false)))

function init!(intro::Intro, terminal::Tachikoma.Terminal)
    captureinput!(intro, terminal)
    flush(terminal.io)
    intro
end

set_wake!(intro::Intro, wake::Function) = (intro.wake[] = wake)
handle_all_key_actions(::Intro) = true
booted(intro) = booted(intro, intro.phase)
booted(intro, ::Nothing) = nothing
booted(intro, ::Union{IntroReady,IntroStarted}) = fetch(intro.loading)::Terminal
task_queue(intro::Intro) = intro.phase === nothing ? nothing : task_queue(booted(intro))
should_quit(intro::Intro) = intro.quit || quitchat(booted(intro))
quitchat(::Nothing) = false
quitchat(terminal::Terminal) = should_quit(terminal)
has_pending_output(intro::Intro) = intro.phase isa IntroStarted && has_pending_output(booted(intro))

function cleanup!(intro::Intro)
    restoreinput!(intro)
    closechat!(booted(intro))
end

closechat!(::Nothing) = false
function closechat!(model::Terminal)
    try
        cleanup!(model)
    finally
        stopweb!(model.web)
    end
end

pre_render!(intro::Intro) = prepare!(intro, booted(intro))
prepare!(intro, ::Nothing) = resizeterminal!(intro.reports, intro.terminal)
prepare!(intro, model::Terminal) = pre_render!(model)
post_render!(intro::Intro) = finish!(intro, booted(intro))
finish!(intro, model::Terminal) = post_render!(model)
function finish!(intro, ::Nothing)
    probeterminal!(intro.reports, intro.terminal)
    intro.quit || boot!(intro, intro.loading)
    intro
end

function boot!(intro, ::Nothing)

    load = intro.load
    intro.loading = Threads.@spawn load()
    intro
end

function boot!(intro, loading::Task)
    istaskdone(loading) && mount!(intro, fetch(loading))
    intro
end

function mount!(intro, model::Terminal)
    model.terminal, model.reports, model.rawcapture = intro.terminal, intro.reports, intro.rawcapture
    set_wake!(model, intro.wake[])
    startterminal!(model, model.terminal)
    intro.terminal = nothing
    intro.phase = IntroReady(max(intro.tick, intro.motion ? settled(intro.art.settings) : 0))
    startweb!(model.web, model)
    intro
end

update!(intro::Intro, event::TaskEvent) = relay!(booted(intro), event)
update!(intro::Intro, event::MouseEvent) = intro.phase isa IntroStarted && relay!(booted(intro), event)
relay!(::Nothing, event) = false
relay!(model::Terminal, event) = update!(model, event)

update!(intro::Intro, event::KeyEvent) = press!(intro, intro.phase, event)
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
    elseif event.action !== key_release && !acceptreport!(intro.reports, terminal, raw)
        key = keyevent(event, raw)
        if key.key === :ctrl_c
            intro.quit = true
        elseif !intro.quit && key.action === key_press && key.key !== :unknown && startable(intro, state)
            intro.phase = IntroStarted(intro.tick, keyid(event))
        end
    end
    intro
end

function press!(intro, state::IntroStarted, event)
    model = booted(intro, state)
    if keyid(event) === state.key
        key = keyevent(event, rawinput(model.terminal))
        if key.action === key_release
            intro.phase = IntroStarted(state.tick, nothing)
        elseif key.action === key_press && intro.tick > state.tick
            intro.phase = IntroStarted(state.tick, nothing)
            update!(model, event)
        end
    elseif event.action !== key_release
        if state.key !== nothing && !model.terminal.kitty_keyboard
            intro.phase = IntroStarted(state.tick, nothing)
        end
        update!(model, event)
    end
    intro
end

function Tachikoma.view(intro::Intro, frame::Frame)
    draw!(intro, frame, intro.phase)
    intro.tick += 1
    frame
end

splash!(intro, frame) = blit!(frame, intro.art, intro.motion ? intro.tick : settled(intro.art.settings))

draw!(intro, frame, ::Nothing) = splash!(intro, frame)
function draw!(intro, frame, state::IntroReady)
    splash!(intro, frame)
    (; prompt_on_frames, prompt_off_frames) = intro.art.settings
    age = intro.tick - state.tick
    if age >= 0 && (!intro.motion || mod(age, prompt_on_frames + prompt_off_frames) < prompt_on_frames)
        overlay!(frame, intro.prompt)
    end
    frame
end

function draw!(intro, frame, state::IntroStarted)
    Tachikoma.view(booted(intro, state), frame)
    age = intro.tick - state.tick
    duration = intro.art.settings.confirm_frames
    intro.motion && age < duration && flash!(frame, age, duration)
    frame
end
