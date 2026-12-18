@settings IntroSettings intro(enabled, motion, boot_after_animation, hit_frames, hold_frames, recoil_frames, prompt_on_frames, prompt_off_frames, confirm_frames)

introsettings(options) = IntroSettings(; options...)
introsettings(settings::IntroSettings) = settings

settled(settings::IntroSettings) = settings.hit_frames + settings.hold_frames - 1 + settings.recoil_frames

include("art.jl")
include("prompt.jl")

struct IntroReady
    tick::Int
end

struct IntroStarted
    tick::Int
end

mutable struct Typeahead
    const input::TextArea
    const events::Vector{Union{KeyEvent,String}}
    paste::Union{Nothing,IOBuffer}
end

Typeahead() = Typeahead(TextArea(), Union{KeyEvent,String}[], nothing)

mutable struct Intro{F,A} <: TerminalInterface
    load::F
    art::A
    prompt::StartPrompt
    motion::Bool
    tick::Int
    performance::Performance
    loading::Union{Nothing,Task}
    phase::Union{Nothing,IntroReady,IntroStarted}
    terminal::Union{Nothing,Tachikoma.Terminal}
    reports::Union{Nothing,Set{Symbol}}
    rawcapture::Bool
    pending::Typeahead
    quit::Bool
    wake::RefValue{Function}
end

Intro(load, settings::IntroSettings) = Intro(load, Overprint(settings), StartPrompt("PRESS ANY KEY TO START"), settings.motion && animations_enabled(), 0, Performance(), nothing, nothing, nothing, nothing, false, Typeahead(), false, Ref{Function}(Returns(false)))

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
    if intro.phase === nothing && intro.loading !== nothing
        # Exit only after the boot task has finished and the terminal is restored.
        wait(intro.loading)
    end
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

framephase(intro::Intro) = intro.phase isa IntroStarted ? ChatFrames : IntroFrames
frameage(intro::Intro) = intro.phase isa IntroStarted ? 0 : intro.tick - 1
isloading(intro::Intro) = intro.phase === nothing && intro.loading !== nothing
pump!(intro::Intro) = intro.phase === nothing ? resizeterminal!(intro.reports, intro.terminal) : pump!(booted(intro))

function presented!(intro::Intro, lag)
    if intro.phase isa IntroStarted
        presented!(booted(intro), lag)
    else
        lag && recover!(intro)
        intro.phase === nothing && !intro.quit && boot!(intro, intro.loading)
    end
end

function recover!(intro::Intro)
    monitor = intro.performance
    last = settled(intro.art.settings)
    if intro.motion && 1 < intro.tick <= last
        elapsed = monitor.frames[frameindex(monitor, monitor.frame)].interval
        intro.tick = min(last, intro.tick + Int(elapsed ÷ monitor.budget) - 1)
    end
    intro
end

function starting(intro)
    staged = intro.art.settings.boot_after_animation || any(mark -> first(mark) === IntroFrames, intro.performance.reported)
    !staged || !intro.motion || intro.tick > settled(intro.art.settings)
end

function boot!(intro, ::Nothing)
    if starting(intro)
        probe!(intro.reports, intro.terminal)
        load = intro.load
        size = intro.performance.size
        intro.loading = Threads.@spawn invokelatest(load, size)
    end
    intro
end

function boot!(intro, loading::Task)
    istaskdone(loading) && mount!(intro, fetch(loading))
    intro
end

function mount!(intro, model::Terminal)
    model.terminal, model.reports, model.rawcapture = intro.terminal, intro.reports, intro.rawcapture
    intro.performance.slice_events = model.performance.slice_events
    model.performance = intro.performance
    sink = repairsink(model)
    model.performance.sink === nothing && sink !== nothing && deliver!(model.performance, sink)
    set_wake!(model, intro.wake[])
    startterminal!(model, model.terminal)
    intro.terminal = nothing
    intro.phase = IntroReady(max(intro.tick, intro.motion ? settled(intro.art.settings) : 0))
    startweb!(model.web, model)
    enter!(intro, model)
    intro
end

update!(intro::Intro, event::TaskEvent) = relay!(booted(intro), event)
update!(intro::Intro, event::MouseEvent) = intro.phase isa IntroStarted && relay!(booted(intro), event)
relay!(::Nothing, event) = false
relay!(model::Terminal, event) = update!(model, event)

function update!(intro::Intro, event::KeyEvent)
    input!(intro.performance)
    press!(intro, intro.phase, event)
end
terminaldriver(intro, ::Nothing) = intro.terminal
terminaldriver(intro, state::IntroReady) = booted(intro, state).terminal
startable(intro, ::Nothing) = false
startable(intro, state::IntroReady) = intro.tick > state.tick

function buffer!(pending, key::KeyEvent)
    push!(pending.events, key)
    handle_key!(pending.input, key)
end

function buffer!(pending, raw)
    if raw == PASTE_END
        text = String(take!(pending.paste))
        pending.paste = nothing
        push!(pending.events, text)
        for char in text
            isprint(char) && handle_key!(pending.input, KeyEvent(:char, char))
        end
    else
        if isnothing(pending.paste)
            pending.paste = IOBuffer()
        else
            write(pending.paste, raw)
        end
        paste!(pending.paste, Tachikoma._input_io())
    end
end

replay!(model, key::KeyEvent) = dispatchkey!(model, key)
replay!(model, text::String) = pasteinto!(model, model.picker, text)

function enter!(intro, model)
    pending = intro.pending
    if isnothing(pending.paste) && !isempty(pending.events)
        intro.phase = IntroStarted(intro.tick)
        for event in pending.events
            replay!(model, event)
        end
        empty!(pending.events)
        clear!(pending.input)
    end
end

function press!(intro, state::Union{Nothing,IntroReady}, event)
    terminal = terminaldriver(intro, state)
    raw = rawinput(terminal)
    pending = intro.pending
    if !isnothing(pending.paste) || raw == PASTE_START
        buffer!(pending, raw)
    elseif event.action !== key_release && !acceptreport!(intro.reports, terminal, raw)
        key = keyevent(event, raw)
        if key.key === :ctrl_c
            intro.quit = true
        elseif startable(intro, state) && (key.key === :enter || key.char == ' ')
            intro.phase = IntroStarted(intro.tick)
        elseif !intro.quit && key.key !== :unknown
            buffer!(pending, key)
        end
    end
    state isa IntroReady && enter!(intro, booted(intro, state))
    intro
end

press!(intro, state::IntroStarted, event) = update!(booted(intro, state), event)

function drawterminal!(intro::Intro, frame)
    draw!(intro, frame, intro.phase)
    if !isempty(intro.pending.events)
        area = anchor(frame.area, frame.area.width, 1; v=:bottom)
        for x in area.x:right(area)
            set!(frame.buffer, x, area.y, Cell(' ', Style(bg=ink(0x140d22))))
        end
        render(intro.pending.input, area, frame.buffer)
    end
    intro.tick += 1
end

function splash!(intro, frame)
    last = settled(intro.art.settings)
    blit!(frame, intro.art, intro.motion ? min(intro.tick, last) : last)
end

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
    drawterminal!(booted(intro, state), frame)
    age = intro.tick - state.tick
    duration = intro.art.settings.confirm_frames
    intro.motion && age < duration && flash!(frame, age, duration)
    frame
end
