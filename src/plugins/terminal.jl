import Tachikoma

keycommand(event::Tachikoma.KeyEvent, bindings=KEYCOMMANDS) = keycommand((event.key, event.char), bindings)
noticeinitial(notice::Notice) = noticeinitial(Val(notice.kind), notice)
noticeinitial(::Val{:started}, notice) = notice.value.initial
noticeinitial(::Val, notice) = Session(notice.session)

present(snapshot, notice::Notice) = present(snapshot, Val(notice.kind), notice.value)
present(snapshot, ::Val{:started}, handle) = merge(snapshot, (; status="Scheduled"))
present(snapshot, ::Val{:commit}, commit) = terminalview(restore(commit); draft=snapshot.draft, status="Running", usage=snapshot.usage)
present(snapshot, ::Val{:finished}, session) = terminalview(session; draft=snapshot.draft, status="Complete", usage=snapshot.usage)
present(snapshot, ::Val{:delta}, delta) = merge(snapshot, (; streaming=snapshot.streaming * delta.text, status="Streaming"))
present(snapshot, ::Val{:status}, status) = merge(snapshot, (; status=string(status)))
present(snapshot, ::Val{:usage}, usage) = merge(snapshot, (; usage="$(usage.input) in · $(usage.output) out · $(usage.cached) cached"))
present(snapshot, ::Val, value) = snapshot

mutable struct TerminalModel{F,B,E} <: Tachikoma.Model
    submit::F
    views::Dict{Symbol,NamedTuple}
    selected::Symbol
    panes::Dict{Symbol,Tachikoma.ScrollPane}
    input::Tachikoma.TextInput
    bindings::B
    inbox::Channel{Notice}
    events::E
    wake::Base.Lockable{Base.RefValue{Function},ReentrantLock}
    quit::Bool
end

function TerminalModel(submit, snapshot::NamedTuple; bindings=KEYCOMMANDS, events=nothing)
    model = TerminalModel(submit, Dict{Symbol,NamedTuple}(snapshot.session => snapshot), snapshot.session, Dict{Symbol,Tachikoma.ScrollPane}(), Tachikoma.TextInput(text=snapshot.draft, label="> "), bindings, Channel{Notice}(Inf), events, Base.Lockable(Ref{Function}(Returns(nothing))), false)
    forward!(model, events)
    model
end

TerminalModel(submit, session::Session; options...) = TerminalModel(submit, terminalview(session); options...)

Tachikoma.should_quit(model::TerminalModel) = model.quit
Tachikoma.cleanup!(model::TerminalModel) = model.submit("/quit")
Tachikoma.set_wake!(model::TerminalModel, wake::Function) = lock(callback -> callback[] = wake, model.wake)
Tachikoma.has_pending_output(model::TerminalModel) = isready(model.inbox)

function forward!(model, events::Channel)
    Threads.@spawn for notice in events
        put!(model.inbox, notice)
        Base.invokelatest(lock(callback -> callback[], model.wake))
    end
end

forward!(model, events::Nothing) = events
function attach!(model::TerminalModel, handle::RunHandle)
    get!(model.views, handle.session, terminalview(handle.initial))
    model.selected = handle.session
    attach!(model, handle, model.events)
end

attach!(model::TerminalModel, handle::RunHandle, ::Nothing) = forward!(model, handle.events)
attach!(model::TerminalModel, handle::RunHandle, ::Channel) = handle
attach!(model::TerminalModel, ::Val{:quit}) = model.quit = true
attach!(model::TerminalModel, session::Session) = (model.views[session.id] = terminalview(session); model.selected = session.id)
attach!(model::TerminalModel, value) = model.views[model.selected] = merge(model.views[model.selected], (; status=string(value)))

function Tachikoma.pre_render!(model::TerminalModel)
    for inbox in Iterators.takewhile(isready, Iterators.repeated(model.inbox))
        notice = take!(inbox)
        snapshot = get!(() -> terminalview(noticeinitial(notice)), model.views, notice.session)
        model.views[notice.session] = present(snapshot, notice)
    end
end

Tachikoma.update!(model::TerminalModel, event::Tachikoma.KeyEvent) = terminalaction!(model, Val(keycommand(event, model.bindings)), event)
Tachikoma.update!(model::TerminalModel, event::Tachikoma.MouseEvent) = Tachikoma.handle_mouse!(transcriptpane(model), event)
terminalaction!(model, ::Val{:edit}, event) = Tachikoma.handle_key!(model.input, event)
terminalaction!(model, ::Val{:scroll}, event) = Tachikoma.handle_key!(transcriptpane(model), event)
terminalaction!(model, ::Val{:quit}, event) = model.quit = true
terminalaction!(model, ::Val{:cancel}, event) = attach!(model, model.submit("/cancel"))
terminalaction!(model, ::Val{:next}, event) = switchsession!(model, -1)
terminalaction!(model, ::Val{:previous}, event) = switchsession!(model, 1)

function switchsession!(model, shift)
    names = sort!(collect(keys(model.views)))
    model.selected = names[mod1(searchsortedfirst(names, model.selected) - shift, length(names))]
    model.submit("/switch $(model.selected)")
end

function terminalaction!(model, ::Val{:submit}, event)
    attach!(model, model.submit(Tachikoma.text(model.input)))
    Tachikoma.clear!(model.input)
end

transcriptpane(model) = get!(() -> Tachikoma.ScrollPane(String[]; word_wrap=true, block=Tachikoma.Block(title="Conversation")), model.panes, model.selected)

function Tachikoma.view(model::TerminalModel, frame::Tachikoma.Frame)
    snapshot = model.views[model.selected]
    rows = Tachikoma.split_layout(Tachikoma.Layout(Tachikoma.Vertical, [Tachikoma.Fixed(3), Tachikoma.Fill(), Tachikoma.Fixed(3), Tachikoma.Fixed(1)]), frame.area)
    names = join(string.(sort(collect(keys(model.views)))), "   ")
    Tachikoma.render(Tachikoma.Paragraph("$(snapshot.session)   ·   $names"; block=Tachikoma.Block(title="Julia Forever")), rows[1], frame.buffer)
    transcript = transcriptpane(model)
    Tachikoma.set_content!(transcript, String.(split(join((snapshot.lines..., snapshot.streaming), "\n"), '\n')))
    Tachikoma.render(transcript, rows[2], frame.buffer)
    inputarea = Tachikoma.render(Tachikoma.Block(title="Message"), rows[3], frame.buffer)
    Tachikoma.render(model.input, inputarea, frame.buffer)
    hints = join(commandcompletions(Tachikoma.text(model.input)), "  ")
    Tachikoma.render(Tachikoma.StatusBar(left=[Tachikoma.Span(" $(snapshot.status)   $(snapshot.usage)   $hints")], right=[Tachikoma.Span(bindinghints(model.bindings) * " ")]), rows[4], frame.buffer)
end

launchterminal(submit, initial=Session(:main); bindings=KEYCOMMANDS, events=nothing, options...) = Tachikoma.app(TerminalModel(submit, initial; bindings, events); options...)

terminalbuffer(snapshot; options...) = terminalbuffer(TerminalModel(Returns(nothing), snapshot); options...)

function terminalbuffer(model::TerminalModel; width=120, height=36)
    backend = Tachikoma.TestBackend(width, height)
    frame = Tachikoma.Frame(backend.buf, Tachikoma.Rect(1, 1, width, height), Tachikoma.GraphicsRegion[], Tachikoma.PixelSnapshot[])
    Tachikoma.view(model, frame)
    backend
end

function renderterminal(path, snapshot; width=120, height=36)
    backend = terminalbuffer(snapshot; width, height)
    Tachikoma.export_svg(String(path), width, height, [copy(backend.buf.content)], [0.0]; cell_w=10, cell_h=20)
end
