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

const WEBPAGE = raw"""<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Julia Forever</title>
<style>body{margin:0;background:#151619;color:#e7e8eb;font:15px/1.5 system-ui}main{max-width:900px;margin:auto;padding:28px}h1{font-size:20px;font-weight:600}pre{white-space:pre-wrap;overflow-wrap:anywhere;font:14px/1.6 ui-monospace,monospace;padding:18px;border:1px solid #34363c;border-radius:10px;min-height:45vh}form,.toolbar{display:flex;gap:10px}input,button,select{font:inherit;color:inherit;background:#22242a;border:1px solid #42454e;border-radius:8px;padding:12px}input,select{flex:1}#status{color:#aeb2bd;font-size:13px;margin:12px 0}</style>
<main><h1>Julia Forever</h1><div class="toolbar"><select id="sessions" aria-label="Session"></select><button id="cancel" type="button">Stop selected</button></div><div id="status">Ready</div><pre id="output"></pre><form><input name="prompt" placeholder="Message or /command" autofocus><button>Send</button></form></main>
<script>
const output=document.querySelector('#output'),status=document.querySelector('#status'),form=document.querySelector('form'),selector=document.querySelector('#sessions'),sessions=new Map();let active='',cursor=0;
function send(text){return fetch('/runs',{method:'POST',body:text}).then(response=>response.json()).then(result=>{if(result.session){active=result.session;sessions.set(active,sessions.get(active)||{events:[],streaming:'',status:'Scheduled'});render()}return result})}
function accept(event){if(event.kind==='status'){status.textContent=event.value;const selected=sessions.get(active);if(selected)selected.status=event.value;return}if(!event.session)return;const state=sessions.get(event.session)||{events:[],streaming:'',status:'Ready'};if(!active)active=event.session;if(event.kind==='started')state.status='Running';if(event.kind==='delta'){state.streaming+=event.value.text;state.status='Streaming'}if(['commit','finished'].includes(event.kind)){state.events=event.value.events;state.streaming='';state.status=event.kind==='finished'?'Complete':'Running'}if(event.kind==='snapshot'){state.events=event.value.events;active=event.session}sessions.set(event.session,state)}
function render(){selector.replaceChildren(...Array.from(sessions.keys(),name=>new Option(name,name)));selector.value=active;const state=sessions.get(active);if(state){output.textContent=state.events.map(event=>event.type+'\n'+event.content).join('\n\n')+'\n'+state.streaming;status.textContent=state.status}}
function refresh(){fetch('/events/'+cursor).then(response=>response.json()).then(feed=>{feed.events.forEach(accept);cursor=feed.next;render();setTimeout(refresh,100)})}
selector.onchange=()=>{active=selector.value;render();send('/switch '+active)};document.querySelector('#cancel').onclick=()=>send('/cancel');form.onsubmit=event=>{event.preventDefault();const input=form.elements.prompt;send(input.value);input.value=''};refresh();
</script></html>"""

struct WebInterface{F,E}
    submit::F
    events::E
    runs::Base.Lockable{Dict{String,NamedTuple},ReentrantLock}
    feed::Base.Lockable{Vector{NamedTuple},ReentrantLock}
end

WebInterface(submit; events=nothing) = WebInterface(submit, events, Base.Lockable(Dict{String,NamedTuple}()), Base.Lockable(NamedTuple[]))

function webregister(interface, handle::RunHandle)
    id = string(handle.id)
    lock(interface.runs) do runs
        get!(runs, id, (; events=(), done=false))
    end
    id
end

webregister(interface, ::Val{:started}, notice) = webregister(interface, notice.value)
webregister(interface, ::Val, notice) = notice.run

function webrecord(interface, notice::Notice)
    webregister(interface, Val(notice.kind), notice)
    id, event = string(notice.run), noticeview(notice)
    lock(interface.runs) do runs
        runs[id] = (; events=(runs[id].events..., event), done=runs[id].done || notice.kind === :finished)
    end
    lock(feed -> push!(feed, event), interface.feed)
end

function webobserve(interface, events::Channel)
    Threads.@spawn for notice in events
        webrecord(interface, notice)
    end
end

webobserve(interface, events::Nothing) = events
webtrack(interface, handle::RunHandle) = webtrack(interface, handle, interface.events)
webtrack(interface, handle::RunHandle, ::Channel) = webregister(interface, handle)
webtrack(interface, handle::RunHandle, ::Nothing) = (webregister(interface, handle); webobserve(interface, handle.events); string(handle.id))
webvalue(session::Session) = (; session=string(session.id), kind="snapshot", value=jsonview(session))
webvalue(value) = (; kind="status", value=string(value))

function webtrack(interface, value)
    id = string(gensym(:command))
    event = merge((; run=id), webvalue(value))
    lock(interface.runs) do runs
        runs[id] = (; events=(event,), done=true)
    end
    lock(feed -> push!(feed, event), interface.feed)
    id
end

websubmission(interface, handle::RunHandle) = (; run=webtrack(interface, handle), session=string(handle.session))
websubmission(interface, session::Session) = (; run=webtrack(interface, session), session=string(session.id))
websubmission(interface, value) = (; run=webtrack(interface, value))
webresponse(interface, ::Val{:GET}, ::Val{:index}, request, path) = HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8"], WEBPAGE)
webresponse(interface, ::Val{:POST}, ::Val{:runs}, request, path) = HTTP.Response(202, ["Content-Type" => "application/json"], JSON.json(websubmission(interface, interface.submit(String(request.body)))))

function webresponse(interface, ::Val{:GET}, ::Val{:runs}, request, path)
    state = lock(runs -> runs[HTTP.unescapeuri(path[2])], interface.runs)
    HTTP.Response(200, ["Content-Type" => "application/json"], JSON.json(state))
end

function webresponse(interface, ::Val{:GET}, ::Val{:events}, request, path)
    offset = parse(Int, get(path, 2, "0"))
    state = lock(interface.feed) do events
        (; next=length(events), events=Tuple(view(events, nextind(events, offset):lastindex(events))))
    end
    HTTP.Response(200, ["Content-Type" => "application/json"], JSON.json(state))
end

function webresponse(interface, request)
    path = split(first(split(request.target, '?')), '/'; keepempty=false)
    webresponse(interface, Val(Symbol(request.method)), Val(Symbol(get(path, 1, "index"))), request, path)
end

function serveweb(submit; host="127.0.0.1", port=8080, events=nothing, options...)
    interface = WebInterface(submit; events)
    webobserve(interface, events)
    HTTP.serve!(request -> webresponse(interface, request), host, port; options...)
end
