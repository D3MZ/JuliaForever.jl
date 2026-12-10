struct CodexVoice
    instructions::String
end

CodexVoice(env::AbstractDict) = CodexVoice(get(env, "JULIAFOREVER_REALTIME_INSTRUCTIONS",
    "You are Julia Forever. Keep spoken replies concise. Use the text chat for work that needs tools."))
interaction(name, service::SessionLauncher{CodexVoice}) = (; id=string(name), kind="session", service.label, transport="webrtc")

const CODEX_CALL_URL = "$CODEX_MEDIA_ROOT/codex/realtime/calls?intent=quicksilver&architecture=avas"
const MAX_VOICE_SDP_BYTES = 64 * 1024
const CODEX_CALL_ID = r"^(?:rtc_[A-Za-z0-9_-]{1,128}|[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})$"

voicesdp(value) = value isa AbstractString && ncodeunits(value) <= MAX_VOICE_SDP_BYTES &&
    occursin(r"\Av=0\r?\n", value) && !occursin('\0', value) && occursin(r"^m=audio "m, value)

function codexvoiceaccount(token)
    parts = split(token, '.')
    length(parts) == 3 || return nothing
    try
        claims = jsoninput(String(base64decode(replace(parts[2], '-' => '+', '_' => '/'))))
        account = get(get(claims, Symbol("https://api.openai.com/auth"), (;)), :chatgpt_account_id, nothing)
        usablebearer(account) ? account : nothing
    catch error
        error isa InterruptException && rethrow()
        nothing
    end
end

function codexcall(voice::CodexVoice, sdp; credential=codexcredential, post=HTTP.post)
    voicesdp(sdp) || throw(CodexError("Invalid live voice offer."))
    thread, session = string(uuid4()), string(uuid4())
    body = JSON.json((; sdp, session=(; voice.instructions, delegation=(type="client",))))
    function voiceheaders(token)
        headers = ["Authorization" => "Bearer $token", "originator" => "julia_forever",
            "openai-alpha" => "quicksilver=v2", "x-session-id" => thread, "thread-id" => thread,
            "session-id" => thread, "voice-session-id" => session]
        account = codexvoiceaccount(token)
        account === nothing || push!(headers, "ChatGPT-Account-Id" => account)
        headers
    end
    (; response, token) = codexauthorized(; credential) do token
        post(CODEX_CALL_URL; headers=[voiceheaders(token); "Content-Type" => "application/json"], body,
            retry=false, redirect=false, cookies=false, status_exception=false, connect_timeout=10, request_timeout=20)
    end
    response.status == 401 && throw(CodexError("Codex sign-in expired. Run `codex login` to sign in again."))
    response.status == 403 && throw(CodexError("This ChatGPT account could not access Codex voice. Check `codex login status`."))
    200 <= response.status < 300 || throw(CodexError("Codex voice returned HTTP $(response.status)."))
    location = first(split(HTTP.header(response, "Location", ""), '?'; limit=2))
    id = last(split(location, '/'; keepempty=true))
    answer = String(response.body)
    occursin(CODEX_CALL_ID, id) && voicesdp(answer) || throw(CodexError("Codex returned an invalid live voice answer."))
    (; id, answer, headers=voiceheaders(token))
end

function codexvoiceevent(event, send, caption)
    kind = get(event, :type, "")
    if kind == "turn.done"
        turn = get(event, :turn, (;))
        role, text = get(turn, :role, ""), get(turn, :transcript, "")
        role in ("user", "assistant") && text isa String && !isempty(text) && caption(role == "user" ? "You" : "Julia", text)
    elseif kind == "delegation.created"
        item = get(event, :item, (;))
        id = get(item, :id, nothing)
        if get(item, :target, "") == "client" && id isa String
            send((type="delegation.context.append", delegation_item_id=id, channel="speakable",
                content=((type="input_text", text="This voice call has no tools. Ask the user to continue this task in the text chat."),)))
        end
    elseif kind == "error"
        throw(CodexError("Codex rejected the live voice session."))
    end
    nothing
end

function codexvoicestream(socket, caption, ready, active)
    send(packet) = HTTP.WebSockets.send(socket, JSON.json(packet))
    started = Channel{Nothing}(0)
    deadline = time() + 20
    timer = Timer(0.05; interval=0.05) do _
        if !active() || (isopen(started) && time() >= deadline)
            try
                HTTP.WebSockets.isclosed(socket) || send((type="session.close",))
            catch error
                error isa InterruptException && rethrow()
            finally
                close(socket)
            end
        end
    end
    try
        for message in socket
            active() || break
            event = jsoninput(message)
            kind = get(event, :type, "")
            kind == "session.closed" && break
            if kind in ("session.started", "session.updated") && isopen(started)
                close(started)
                ready()
            end
            codexvoiceevent(event, send, caption)
        end
        !isopen(started) || !active() || throw(CodexError("Codex voice did not start. Try reconnecting."))
    finally
        close(timer)
    end
    nothing
end

function (voice::CodexVoice)(sdp, answer, caption, ready, active; call=codexcall, connect=HTTP.WebSockets.open)
    try
        session = call(voice, sdp)
        active() || return
        connect("wss://api.openai.com/v1/live/$(session.id)"; session.headers, redirect=false, cookies=false,
            connect_timeout=10, response_header_timeout=15, write_idle_timeout=5, suppress_close_error=true) do socket
            active() || return
            answer(session.answer)
            codexvoicestream(socket, caption, ready, active)
        end
    catch error
        error isa InterruptException && rethrow()
        active() || return
        error isa CodexError && rethrow()
        throw(CodexError("Could not connect to Codex live voice. Check the network and Codex sign-in."))
    end
    nothing
end
