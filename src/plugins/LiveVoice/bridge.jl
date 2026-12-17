mutable struct VoiceBridge{F}
    context::Conversation
    adapt::F
    routing::ReentrantLock
    lasttask::String
end

const VOICE_BRIDGE = ScopedValues.ScopedValue{Union{Nothing,VoiceBridge}}(nothing)
function withvoice(operation, host::Host, session, client, adapt)
    bridge = VoiceBridge(Conversation(host, session, client), adapt, ReentrantLock(), "")
    ScopedValues.with(operation, VOICE_BRIDGE => bridge)
end
withvoice(operation, ::Nothing, session, client, adapt) = operation()

struct VoiceIntent
    task::Bool
    text::String
    message::Union{Nothing,Int}
end

function submit(bridge::VoiceBridge, text, ::Nothing)
    (; host, chat, client) = bridge.context
    submit(host, chat, UserMessage(text); client, adapt=bridge.adapt)
end

function submit(bridge::VoiceBridge, text, index::Int)
    (; host, chat, client) = bridge.context
    name = messageid(index)
    id = recipients(hoststate(host), chat)[name]
    reply = ThreadReply(id, UserMessage("@$name $text"))
    enqueue!(host, chat, reply, bridge.adapt; client).input
end

function route!(bridge::VoiceBridge, turn, active)
    (; host, chat) = bridge.context
    agent = hoststate(host).agent
    settings = agent.settings
    selection = fastenabled(settings) ? fastsettings(settings) : settings.model
    input = JSON.json((; turn.previous, bridge.lasttask, turn.speech))
    instructions = settings.live_voice.intent * JSON.json(schema(VoiceIntent))
    intent = parse(VoiceIntent, requestreply(agent, selection, instructions, input))
    launch = intent.task && !isempty(strip(intent.text)) && active()
    rundiagnostic(logging(agent), chat, :live_voice, :voice_intent, (; turn=turn.id, task=launch))
    if launch
        handle = submit(bridge, intent.text, intent.message)
        ids = messageids(hoststate(host).sessions[chat])
        index = only(i for (i, id) in enumerate(ids) if id === handle.session)
        bridge.lasttask = "@$(messageid(index)): $(intent.text)"
        handle
    else
        intent.text
    end
end

voiceanswer(text::String) = text
voiceanswer(handle::RunHandle) = string(replyvalue(fetch(handle.result)))

function delegatevoice!(respond, turn, calls, active)
    bridge = VOICE_BRIDGE[]
    errormonitor(Threads.@spawn begin
        work = lock(() -> route!(bridge, turn, active), bridge.routing)
        answer = voiceanswer(work)
        active() && respond(calls, answer)
    end)
end

function voicesender(socket)
    gate = ReentrantLock()
    packet -> lock(() -> HTTP.WebSockets.send(socket, JSON.json(packet)), gate)
end

function voiceevents(handle, socket, active, ready; starts=("session.updated",), deadline=Inf, stop=close)
    started = false
    connected() = active() && !HTTP.WebSockets.isclosed(socket)
    timer = Timer(_ -> (!active() || (!started && time() >= deadline)) && stop(socket), 0.05; interval=0.05)
    try
        events = (jsoninput(message) for message in socket)
        for event in Iterators.takewhile(event -> active() && event.type != "session.closed", events)
            kind = event.type
            if !started && kind in starts
                started = true
                ready()
            end
            handle(event, connected)
        end
    finally
        close(timer)
    end
    started
end
