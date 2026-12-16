mutable struct VoiceBridge{F}
    context::Conversation
    adapt::F
    requests::Set{String}
    transcript::String
    delegated::String
end

const VOICE_BRIDGE = ScopedValues.ScopedValue{Union{Nothing,VoiceBridge}}(nothing)
function withvoice(operation, host::Host, session, client, adapt)
    bridge = VoiceBridge(Conversation(host, session, client), adapt, Set{String}(), "", "")
    ScopedValues.with(operation, VOICE_BRIDGE => bridge)
end
withvoice(operation, ::Nothing, session, client, adapt) = operation()

function transcript!(role, text, caption)
    caption(role, text)
    bridge = VOICE_BRIDGE[]
    if bridge !== nothing
        if role == "You"
            # Codex can delegate before turn.done. The agent journals that turn, not the spoken acknowledgement.
            bridge.transcript = strip(text) == bridge.delegated ? "" : text
            bridge.delegated = ""
        elseif !isempty(bridge.transcript)
            (; host, chat) = bridge.context
            message = ChatMessage(UserMessage(bridge.transcript))
            bridge.transcript = ""
            lock(host.state) do state
                turn = recordmessage!(host, state[].sessions[chat], state[].agent, message, (message.input, FinalResponse(text)))
                publishhost!(host, routed(Notice(turn.id, turn.id, :snapshot, turn), chat))
            end
        end
    end
end

function voiceanswer(bridge, prompt)
    (; host, chat, client) = bridge.context
    handle = submit(host, chat, UserMessage(prompt); client, adapt=bridge.adapt)
    result = fetch(handle.result)
    result.status === :complete ? string(result.response) : "Agent $(result.status). Check the text conversation for details."
end

function delegatevoice!(respond, id, prompt, active)
    bridge = VOICE_BRIDGE[]
    if bridge === nothing || isempty(strip(prompt))
        respond("Could not identify the request or its conversation. Please repeat it.")
    elseif id ∉ bridge.requests
        push!(bridge.requests, id)
        bridge.delegated = isempty(bridge.transcript) ? strip(prompt) : ""
        bridge.transcript = ""
        errormonitor(Threads.@spawn begin
            answer = try
                voiceanswer(bridge, prompt)
            catch error
                error isa InterruptException && rethrow()
                "Agent submission failed. Check the text conversation."
            end
            active() && respond(answer)
        end)
    end
end

function voicesender(socket)
    guard = ReentrantLock()
    packet -> lock(() -> HTTP.WebSockets.send(socket, JSON.json(packet)), guard)
end

function voiceevents(handle, socket, active, ready; starts=("session.updated",), deadline=Inf, stop=close)
    started = false
    connected() = active() && !HTTP.WebSockets.isclosed(socket)
    timer = Timer(_ -> (!active() || (!started && time() >= deadline)) && stop(socket), 0.05; interval=0.05)
    try
        for message in socket
            active() || break
            event = jsoninput(message)
            kind = get(event, :type, "")
            kind == "session.closed" && break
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
