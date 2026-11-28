import Tachikoma, HTTP, JSON

const SLASHCOMMANDS = Tuple("/" * string(name) => name for name in (:new, :switch, :fork, :resume, :model, :skills, :agents, :cancel, :compact, :settings, :help, :quit))
const KEYCOMMANDS = ((:enter, '\0') => :submit, (:escape, '\0') => :quit, (:ctrl, 'x') => :cancel, (:tab, '\0') => :next, (:backtab, '\0') => :previous, (:pageup, '\0') => :scroll, (:pagedown, '\0') => :scroll, (:home, '\0') => :scroll, (:end_key, '\0') => :scroll)

command(text::AbstractString) = command(Val(get(Dict(SLASHCOMMANDS), get(split(text; limit=2), 1, ""), :submit)), text)
command(::Val{:submit}, text) = (; name=:submit, argument=String(text))
command(::Val{Name}, text) where Name = (; name=Name, argument=String(get(split(text; limit=2), 2, "")))
commandcompletions(prefix::AbstractString) = sort(filter(name -> startswith(name, prefix) && startswith(prefix, "/"), collect(first.(SLASHCOMMANDS))))
keybinding(pair::Pair) = pair
keybinding(binding::NamedTuple) = (Symbol(binding.key), only(binding.character)) => Symbol(binding.command)
keybindings(overrides=()) = merge(Dict(KEYCOMMANDS), Dict(keybinding.(collect(overrides))))
keycommand(key::Tuple, bindings=KEYCOMMANDS) = get(Dict(bindings), key, :edit)
keycommand(event::Tachikoma.KeyEvent, bindings=KEYCOMMANDS) = keycommand((event.key, event.char), bindings)
keylabel(key::Tuple) = keylabel(Val(first(key)), last(key))
keylabel(::Val{Key}, character) where Key = get((enter="Enter", escape="Esc", tab="Tab", backtab="Shift+Tab", pageup="PgUp", pagedown="PgDn", home="Home", end_key="End"), Key, join(uppercasefirst.(split(string(Key), '_')), "+"))
keylabel(::Val{:char}, character) = string(character)
keylabel(::Val{:ctrl}, character) = "Ctrl+$(uppercase(character))"

function bindinghints(bindings)
    mapping = Dict(bindings)
    preferred = first.(KEYCOMMANDS)
    ordered = (preferred..., sort!(setdiff(collect(keys(mapping)), preferred); by=string)...)
    groups = ((:submit, "send", 1), (:next, "session", 1), (:scroll, "scroll", 2), (:cancel, "stop", 1), (:quit, "quit", 1))
    hints = (join(Iterators.take((keylabel(key) for key in ordered if get(mapping, key, :edit) === action), count), "/") => label for (action, label, count) in groups)
    join(("$chords $label" for (chords, label) in hints if !isempty(chords)), "  ")
end

eventtext(event::UserMessage) = string(event.content)
eventtext(event::FinalResponse) = string(event.content)
eventtext(event::ToolRequests) = join((event.content, ("$(call.name)($(call.arguments))" for call in event.calls)...), "\n")
eventtext(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "\n")
eventtext(event::Event) = sprint(show, event)

eventlabel(::UserMessage) = "You"
eventlabel(::FinalResponse) = "Assistant"
eventlabel(::ToolRequests) = "Tool requests"
eventlabel(::ToolsCompleted) = "Tool results"
eventlabel(event::Event) = string(nameof(typeof(event)))

eventlines(event::Event) = (eventlabel(event), eventtext(event), "")
plainview(session::Session) = join(Iterators.flatten(eventlines.(session.history)), "\n")
jsonview(session::Session) = (; session=string(session.id), events=map(event -> (; type=string(nameof(typeof(event))), content=eventtext(event)), session.history))
terminalview(session::Session; draft="", status="Ready", usage="") = (; session=session.id, lines=Tuple(Iterators.flatten(eventlines.(session.history))), streaming="", draft=String(draft), status=String(status), usage=String(usage))

noticevalue(::Val{:started}, handle) = (; session=string(handle.session), run=string(handle.id))
noticevalue(::Val{:commit}, commit) = jsonview(restore(commit))
noticevalue(::Val{:finished}, session) = jsonview(session)
noticevalue(::Val{:delta}, delta) = (; kind=string(delta.kind), text=delta.text)
noticevalue(::Val, value) = string(value)
noticeview(notice::Notice) = (; session=string(notice.session), run=string(notice.run), kind=string(notice.kind), value=noticevalue(Val(notice.kind), notice.value))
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
        snapshot = get(model.views, notice.session, terminalview(noticeinitial(notice)))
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
    names = sort(collect(keys(model.views)))
    model.selected = Dict(zip(names, circshift(names, shift)))[model.selected]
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

function clirun(output, handle::RunHandle)
    Threads.@spawn for notice in handle.events
        lock(output) do stream
            println(stream, JSON.json(noticeview(notice)))
        end
    end
end

clirun(output, value) = Threads.@spawn lock(stream -> println(stream, value), output)
isquit(::Val{:quit}) = true
isquit(value) = false

launchcli(submit; input=stdin, output=stdout, events=nothing) = launchcli(submit, events; input, output)

function launchcli(submit, ::Nothing; input, output)
    destination = Base.Lockable(output)
    Threads.@spawn begin
        results = Iterators.takewhile(!isquit, (submit(line) for line in eachline(input)))
        readers = map(value -> clirun(destination, value), results)
        wait.(readers)
    end
end

clilifecycle!(state, ::Val{:started}, id) = push!(state.started, id)
clilifecycle!(state, ::Val{:finished}, id) = push!(state.finished, id)
clilifecycle!(state, ::Val, id) = id
clisubmitted(state, handle::RunHandle) = (handle.id,)
clisubmitted(state, value) = (lock(stream -> println(stream, value), state.output); ())

function launchcli(submit, events::Channel; input, output)
    state = (; output=Base.Lockable(output), condition=Threads.Condition(), started=Set{Symbol}(), finished=Set{Symbol}())
    Threads.@spawn for notice in events
        lock(stream -> println(stream, JSON.json(noticeview(notice))), state.output)
        lock(state.condition) do
            clilifecycle!(state, Val(notice.kind), notice.run)
            notify(state.condition)
        end
    end
    Threads.@spawn begin
        results = Iterators.takewhile(!isquit, (submit(line) for line in eachline(input)))
        submitted = Set(Iterators.flatten(map(value -> clisubmitted(state, value), results)))
        lock(state.condition) do
            for condition in Iterators.takewhile(_ -> !((submitted ∪ state.started) ⊆ state.finished), Iterators.repeated(state.condition))
                wait(condition)
            end
        end
    end
end

include("web.jl")
