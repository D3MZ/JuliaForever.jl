struct CodexVoice
    instructions::String
end

CodexVoice(env::AbstractDict; settings=DEFAULTS.live_voice) = CodexVoice(get(env, "JULIAFOREVER_REALTIME_INSTRUCTIONS", settings.codex_instructions))
interaction(name, service::SessionLauncher{CodexVoice}) = ((; id=string(name), kind="session", service.label, transport="webrtc"),)

const CODEX_CALL_URL = "$CODEX_MEDIA_ROOT/codex/realtime/calls?intent=quicksilver&architecture=avas"
function codexvoiceaccount(token)
    payload = split(token, '.'; limit=3)[2]
    claims = JSON.parse(base64decode(rpad(replace(payload, '-' => '+', '_' => '/'), 4 * cld(ncodeunits(payload), 4), '=')))
    get(claims["https://api.openai.com/auth"], "chatgpt_account_id", "")
end

function codexcall(voice::CodexVoice, sdp; credential=codexcredential, post=HTTP.post)
    thread, session = string(uuid4()), string(uuid4())
    body = JSON.json((; sdp, session=(; voice.instructions, delegation=(type="client",))))
    function voiceheaders(token)
        headers = [bearerheaders(token)..., "originator" => "julia_forever",
            "openai-alpha" => "quicksilver=v2", "x-session-id" => thread, "thread-id" => thread,
            "session-id" => thread, "voice-session-id" => session]
        account = codexvoiceaccount(token)
        isempty(account) || push!(headers, "ChatGPT-Account-Id" => account)
        headers
    end
    token = credential()
    response = post(CODEX_CALL_URL; headers=[voiceheaders(token); "Content-Type" => "application/json"], body,
        retry=false, redirect=false, cookies=false, connect_timeout=10, request_timeout=20)
    location = first(split(HTTP.header(response, "Location", ""), '?'; limit=2))
    id = last(split(location, '/'; keepempty=true))
    answer = String(response.body)
    (; id, answer, headers=voiceheaders(token))
end

function codexvoiceevent(event, send, caption, active=Returns(true))
    kind = get(event, :type, "")
    if kind == "turn.done"
        turn = get(event, :turn, (;))
        role, text = get(turn, :role, ""), get(turn, :transcript, "")
        role in ("user", "assistant") && text isa String && !isempty(text) && transcript!(role == "user" ? "You" : "Julia", text, caption)
    elseif kind == "delegation.created"
        item = get(event, :item, (;))
        id = get(item, :id, nothing)
        if get(item, :target, "") == "client" && id isa String
            prompt = join(part.text for part in get(item, :content, ()) if get(part, :type, "") == "input_text" && get(part, :text, nothing) isa String)
            delegatevoice!(id, prompt, active) do text
                send((type="delegation.context.append", delegation_item_id=id, channel="speakable", content=((; type="input_text", text),)))
            end
        end
    end
    event
end

function codexvoicestream(socket, caption, ready, active)
    send = voicesender(socket)
    function stop(socket)
        try
            HTTP.WebSockets.isclosed(socket) || send((type="session.close",))
        finally
            close(socket)
        end
    end
    voiceevents(socket, active, ready; starts=("session.started", "session.updated"), deadline=time() + 20, stop) do event, connected
        codexvoiceevent(event, send, caption, connected)
    end
    socket
end

function (voice::CodexVoice)(sdp, answer, caption, ready, active; call=codexcall, connect=HTTP.WebSockets.open)
    session = call(voice, sdp)
    if active()
        connect("wss://api.openai.com/v1/live/$(session.id)"; session.headers, redirect=false, cookies=false,
            connect_timeout=10, response_header_timeout=15, write_idle_timeout=5) do socket
            if active()
                answer(session.answer)
                codexvoicestream(socket, caption, ready, active)
            end
            socket
        end
    end
    voice
end
