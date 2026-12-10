using Test
import JuliaForever5

@testset "Provider stream contracts" begin
    request = (; model=JuliaForever5.Model(; protocol=:openai, model="test-model"), history=(), system="", tools=(), headers=(), options=(;))
    completed = (type="response.completed", response=(status="completed", output=((type="message", id="remote-item", content=((type="output_text", text="hello"),)),), usage=(input_tokens=3, output_tokens=1)))
    emitted = JuliaForever5.StreamDelta[]
    calls = Ref(0)
    function respond(url; sse_callback, options...)
        calls[] += 1
        sse_callback((data="",))
        sse_callback((data=JuliaForever5.JSON.json((type="response.output_text.delta", delta="hello")),))
        sse_callback((data="[DONE]",))
        sse_callback((data=JuliaForever5.JSON.json(completed),))
        (; status=200)
    end
    result = JuliaForever5.responsesstream(request, delta -> push!(emitted, delta); post=respond)
    @test result isa JuliaForever5.FinalResponse
    @test result.content == "hello"
    @test result.usage.input == 3
    @test only(result.native.blocks).id == "remote-item"
    codex = JuliaForever5.responsesreply(JuliaForever5.Model(; protocol=:codex, model="test-model"), JuliaForever5.symbolkeys(completed.response))
    @test !haskey(only(codex.native.blocks), :id)
    @test only(emitted).text == "hello"
    @test calls[] == 1

    calls[] = 0
    interrupted(url; options...) = (calls[] += 1; (; status=200))
    result = JuliaForever5.responsesstream(request, identity; post=interrupted)
    @test result isa JuliaForever5.ChatGPTFailure
    @test occursin("after retrying", result.message)
    @test calls[] == 2

    calls[] = 0
    function partial(url; sse_callback, options...)
        calls[] += 1
        sse_callback((data=JuliaForever5.JSON.json((type="response.output_text.delta", delta="partial")),))
        throw(EOFError())
    end
    @test JuliaForever5.responsesstream(request, identity; post=partial) isa JuliaForever5.ChatGPTFailure
    @test calls[] == 1

    empty = (; streamed=false, terminal=(;), code="", deltas=())
    @test JuliaForever5.responseoutcome(401, empty) === :unauthorized
    @test JuliaForever5.responseoutcome(403, empty) isa JuliaForever5.ChatGPTFailure
    @test JuliaForever5.responseoutcome(429, empty) isa JuliaForever5.ChatGPTFailure
    @test JuliaForever5.responseoutcome(503, empty) isa JuliaForever5.ChatGPTFailure
    @test JuliaForever5.responseoutcome(200, merge(empty, (; code="server_error"))) === :interrupted
    @test JuliaForever5.responseoutcome(200, merge(empty, (; code="subscription_sharing_usage_limit_exceeded"))) isa JuliaForever5.ChatGPTFailure
    @test JuliaForever5.responsecode((code="secret: do not expose",)) == "unknown"
    @test JuliaForever5.responsecode((code="invalid_request",)) == "invalid_request"
    @test JuliaForever5.fasttext(JuliaForever5.FinalResponse("  useful label  ")) == "useful label"
    @test JuliaForever5.fasttext(JuliaForever5.FinalResponse(123)) == ""
    @test JuliaForever5.calllabel(Dict("label" => "\x01  Reading settings  ")) == "Reading settings"
    @test JuliaForever5.calllabel(Dict("label" => 17)) == ""
    @test JuliaForever5.calllabel(Dict("label" => "caption", "extra" => true)) == ""
end

@testset "Model catalogue pagination" begin
    pages = [
        Dict("data" => [Dict("id" => "model-a"), Dict("id" => "with spaces"), Dict("id" => "model-a")], "has_more" => true, "last_id" => "cursor"),
        Dict("data" => [Dict("id" => "model-b")], "has_more" => false),
    ]
    queries = NamedTuple[]
    function getmodels(url; query, options...)
        push!(queries, query)
        JuliaForever5.HTTP.Response(200, JuliaForever5.JSON.json(pages[length(queries)]))
    end
    catalogue = JuliaForever5.httpmodels(Val(:anthropic), "mock://models", (); get=getmodels)
    @test getfield.(catalogue.entries, :id) == ["model-a", "model-b"]
    @test isempty(catalogue.message)
    @test queries == [(;), (; after_id="cursor")]
    failed(url; options...) = JuliaForever5.HTTP.Response(503)
    @test occursin("HTTP 503", JuliaForever5.httpmodels(Val(:chat), "mock://models", (); get=failed).message)
    malformed(url; options...) = JuliaForever5.HTTP.Response(200, "{}")
    @test occursin("did not return", JuliaForever5.httpmodels(Val(:chat), "mock://models", (); get=malformed).message)
    @test JuliaForever5.nextmodelpage(Val(:gemini), Dict("nextPageToken" => "next")) == ((; pageToken="next"),)
    @test isempty(JuliaForever5.nextmodelpage(Val(:chat), Dict()))
end

@testset "Authorization callback races and persistence" begin
    callback = JuliaForever5.chatgptcallback("expected-state")
    request(target; method="GET") = JuliaForever5.HTTP.Request(method, target)
    @test callback.handler(request("/unrelated")).status == 404
    @test callback.handler(request("/auth/callback?state=wrong")).status == 400
    @test callback.handler(request("/auth/callback?state=expected-state"; method="POST")).status == 405
    @test callback.handler(request("/auth/callback?state=expected-state")).status == 400
    @test !isready(callback.result)
    target = "/auth/callback?state=expected-state&code=authorization&client_id=test-client"
    attempts = [Threads.@spawn(callback.handler(request(target))) for _ in 1:16]
    @test sort(getfield.(fetch.(attempts), :status)) == [200; fill(409, 15)]
    @test fetch(callback.result) == (; denied=false, code="authorization", client_id="test-client")
    denied = JuliaForever5.chatgptcallback("state")
    @test denied.handler(request("/auth/callback?state=state&error=denied")).status == 400
    @test fetch(denied.result).denied

    mktempdir() do directory
        path = joinpath(directory, "credentials.toml")
        old = JuliaForever5.ChatGPTCredential("old-bearer", "refresh-token", "test-client", time() - 1)
        @test JuliaForever5.savechatgptcredential(path, old) === old
        attempts = Ref(0)
        function refresh(url; options...)
            attempts[] += 1
            JuliaForever5.HTTP.Response(200, JuliaForever5.JSON.json(Dict("access_token" => "new-bearer", "refresh_token" => "new-refresh", "expires_in" => 3600, "scope" => JuliaForever5.CHATGPT_DIRECT_SCOPE)))
        end
        results = fetch.([Threads.@spawn(JuliaForever5.chatgptcredential(path; post=refresh)) for _ in 1:8])
        @test all(credential -> credential.access == "new-bearer", results)
        @test attempts[] == 1
        @test JuliaForever5.readchatgptcredential(path).refresh == "new-refresh"
        @test JuliaForever5.chatgptlogout(path) == path
        @test !isfile(path)
        @test JuliaForever5.chatgptlogout(path) == path
    end
end

@testset "Web route and workspace contracts" begin
    interface = JuliaForever5.Web(identity)
    request(method, target) = JuliaForever5.HTTP.Request(method, target, ["Host" => "localhost"])
    @test JuliaForever5.respond(interface, request("GET", "/runs")).status == 404
    @test JuliaForever5.respond(interface, request("GET", "/runs/unknown")).status == 404
    @test JuliaForever5.respond(interface, request("GET", "/events/invalid")).status == 400
    @test JuliaForever5.respond(interface, request("GET", "/events/-1")).status == 400
    @test JuliaForever5.respond(interface, request("GET", "/events/1")).status == 400
    events = JuliaForever5.respond(interface, request("GET", "/events/0"))
    @test events.status == 200
    @test JuliaForever5.JSON.parse(String(events.body))["next"] == 0
    @test JuliaForever5.respond(interface, request("POST", "/components/unknown")).status == 404
    malicious = JuliaForever5.HTTP.Request("GET", "/state", ["Host" => "evil.example"])
    @test JuliaForever5.respond(interface, malicious; loopback=true).status == 403
    cross = JuliaForever5.HTTP.Request("POST", "/runs", ["Host" => "localhost", "Origin" => "https://evil.example"])
    @test JuliaForever5.respond(interface, cross; loopback=true).status == 403

    access = JuliaForever5.WebAccess()
    @test JuliaForever5.publish!(access, "https://public.example") === access
    link = JuliaForever5.weblink(access)
    token = split(link.url, "#access=")[2]
    redemption = JuliaForever5.HTTP.Request("POST", "/access", [], token)
    @test JuliaForever5.webredeem(access, redemption).status == 200
    @test JuliaForever5.webredeem(access, redemption).status == 401
    @test JuliaForever5.issue!(access) === access
    @test JuliaForever5.weblink(access).url != link.url

    workspace = JuliaForever5.WebWorkspace()
    generation = JuliaForever5.workspacegeneration(workspace, :chat)
    screen = JuliaForever5.WebScreen(workspace, :turn, :chat, generation, 1, nothing, identity)
    @test display(screen, "hello") == "Updated workspace."
    @test only(JuliaForever5.scene(workspace, :turn).inline).content == "hello"
    @test JuliaForever5.reset!(workspace, :chat, (:turn,)) === workspace
    @test isempty(JuliaForever5.scene(workspace, :turn).inline)
    @test display(screen, "stale").error == "This turn's workspace has been reset."
end

@testset "Live voice cancellation" begin
    voice = JuliaForever5.LiveVoice("test-token", "test-model", "test-speaker", "test-transcription", "test instructions")
    stopped = Threads.Atomic{Bool}(true)
    connect(callback, url; options...) = callback(())
    @test JuliaForever5.livevoice(voice, () -> UInt8[], identity, (role, text) -> text, identity, stopped; connect) === voice
    @test hasmethod(JuliaForever5.realtimevoice, Tuple{Any,JuliaForever5.LiveVoice,Any,Any,Any,Any,Any})
end

struct VoiceSocket
    messages::Vector{String}
    sent::Vector{String}
end
Base.iterate(socket::VoiceSocket, state...) = iterate(socket.messages, state...)
Base.close(socket::VoiceSocket) = socket
JuliaForever5.WS.send(socket::VoiceSocket, packet::String) = push!(socket.sent, packet)

@testset "Live voice session payload" begin
    voice = JuliaForever5.LiveVoice("test-token", "test-model", "test-speaker", "test-transcription", "test instructions")
    messages = JuliaForever5.JSON.json.([
        (type="conversation.item.input_audio_transcription.completed", transcript="hello"),
        (type="response.output_audio_transcript.done", transcript="reply"),
        (type="response.output_audio.delta", delta="YXVkaW8="),
    ])
    socket = VoiceSocket(messages, String[])
    captions, audio = Tuple{String,String}[], NamedTuple[]
    stopped = Threads.Atomic{Bool}(false)
    @test JuliaForever5.realtimevoice(socket, voice, () -> UInt8[], packet -> push!(audio, packet), (role, text) -> push!(captions, (role, text)), () -> true, stopped) === voice
    update = JuliaForever5.JSON.parse(only(socket.sent))
    @test update["session"]["instructions"] == voice.instructions
    @test update["session"]["audio"]["input"]["transcription"]["model"] == voice.transcription
    @test update["session"]["audio"]["output"]["voice"] == voice.speaker
    @test captions == [("You", "hello"), ("Julia", "reply")]
    @test only(audio).sampleRate == JuliaForever5.LIVE_AUDIO_RATE
end

@testset "Responses timeout recovery and stateless replay" begin
    model = JuliaForever5.Model(; protocol=:openai, model="test-model")
    timeouts = JuliaForever5.ResponseSettings(; connect_timeout_seconds=3, read_idle_timeout_seconds=11, request_timeout_seconds=0)
    request = (; model, history=(), system="", tools=(), headers=(), options=(stream=false, store=true), responses=timeouts)
    completed = (type="response.completed", response=(status="completed", output=((type="message", id="opaque-item", content=((type="output_text", text="recovered"),)),)))
    calls, options = Ref(0), NamedTuple[]
    function timeoutthencomplete(url; kwargs...)
        calls[] += 1
        push!(options, (; kwargs...))
        if calls[] == 1
            throw(JuliaForever5.HTTP.TimeoutError("read_idle", 11_000_000_000))
        else
            kwargs[:sse_callback]((data=JuliaForever5.JSON.json(completed),))
            (; status=200)
        end
    end
    response = JuliaForever5.responsesstream(request, identity; post=timeoutthencomplete)
    @test response.content == "recovered"
    @test calls[] == 2
    @test all(option -> option.connect_timeout == 3 && option.read_idle_timeout == 11 && option.request_timeout == 0 && !option.cookies, options)
    @test all(option -> !JuliaForever5.jsoninput(option.body).store && JuliaForever5.jsoninput(option.body).stream, options)
    @test only(response.native.blocks).id == "opaque-item"
    replay = merge(request, (; history=(response,)))
    @test only(JuliaForever5.responsesinput(replay)).id == "opaque-item"
    @test JuliaForever5.responsesinput(replay) isa Vector{NamedTuple}
    @test JuliaForever5.responsesinput(merge(request, (; history=ntuple(_ -> JuliaForever5.UserMessage("message"), 128)))) isa Vector{NamedTuple}
    @test_throws ArgumentError JuliaForever5.responsesettings((connect_timeout_seconds=-1,))

    calls[] = 0
    function alwaystimeout(url; kwargs...)
        calls[] += 1
        throw(JuliaForever5.HTTP.TimeoutError("read_idle", 11_000_000_000))
    end
    failure = JuliaForever5.responsesstream(request, identity; post=alwaystimeout)
    @test failure isa JuliaForever5.ChatGPTFailure
    @test occursin("read_idle", failure.message)
    @test calls[] == 2

    calls[] = 0
    function partialtimeout(url; sse_callback, kwargs...)
        calls[] += 1
        sse_callback((data=JuliaForever5.JSON.json((type="response.output_text.delta", delta="partial")),))
        throw(JuliaForever5.HTTP.TimeoutError("read_idle", 11_000_000_000))
    end
    @test JuliaForever5.responsesstream(request, identity; post=partialtimeout) isa JuliaForever5.ChatGPTFailure
    @test calls[] == 1

    calls[] = 0
    function completedtimeout(url; sse_callback, kwargs...)
        calls[] += 1
        sse_callback((data=JuliaForever5.JSON.json(completed),))
        throw(JuliaForever5.HTTP.TimeoutError("read_idle", 11_000_000_000))
    end
    @test JuliaForever5.responsesstream(request, identity; post=completedtimeout).content == "recovered"
    @test calls[] == 1
    function invalidterminal(url; sse_callback, kwargs...)
        sse_callback((data="{\"type\":\"response.completed\",\"response\":null}",))
        (; status=200)
    end
    @test JuliaForever5.responsesstream(request, identity; post=invalidterminal) isa JuliaForever5.ChatGPTFailure
end

@testset "Codex voice subscription and event contracts" begin
    voice = JuliaForever5.CodexVoice(Dict())
    launcher = JuliaForever5.SessionLauncher("Live voice", voice)
    @test only(JuliaForever5.interaction(:live_voice, launcher)).transport == "webrtc"
    @test only(JuliaForever5.interactions((; live_voice=launcher))).transport == "webrtc"
    claims = JuliaForever5.base64url(JuliaForever5.JSON.json(Dict("https://api.openai.com/auth" => Dict("chatgpt_account_id" => "test-account"))))
    @test JuliaForever5.codexvoiceaccount("header.$claims.signature") == "test-account"
    @test JuliaForever5.codexvoiceaccount("invalid") == ""
    @test JuliaForever5.codexvoiceaccount("not.base64!.jwt") == ""
    offer = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
    @test JuliaForever5.voicesdp(offer)
    @test !JuliaForever5.voicesdp(offer * "\0")
    @test !JuliaForever5.voicesdp(offer * repeat(" ", JuliaForever5.MAX_VOICE_SDP_BYTES))
    renewals, sentheaders = Bool[], Any[]
    credential(; refreshToken) = (push!(renewals, refreshToken); refreshToken ? "renewed" : "expired")
    function post(url; headers, kwargs...)
        push!(sentheaders, headers)
        if Dict(headers)["Authorization"] == "Bearer expired"
            JuliaForever5.HTTP.Response(401)
        else
            JuliaForever5.HTTP.Response(201, ["Location" => "/v1/live/rtc_fixture"], offer)
        end
    end
    session = JuliaForever5.codexcall(voice, offer; credential, post)
    @test renewals == [false, true]
    @test session.id == "rtc_fixture" && session.answer == offer
    @test Dict(session.headers)["Authorization"] == "Bearer renewed"
    @test Dict(first(sentheaders))["voice-session-id"] == Dict(last(sentheaders))["voice-session-id"]
    @test_throws JuliaForever5.CodexError JuliaForever5.codexcall(voice, "invalid"; credential, post)

    captions, packets = Tuple{String,String}[], NamedTuple[]
    caption = (role, text) -> push!(captions, (role, text))
    event = (type="turn.done", turn=(role="assistant", transcript="reply"))
    @test JuliaForever5.codexvoiceevent(event, packet -> push!(packets, packet), caption) === event
    @test captions == [("Julia", "reply")]
    JuliaForever5.codexvoiceevent((type="delegation.created", item=(id="delegation", target="client")), packet -> push!(packets, packet), caption)
    @test only(packets).type == "delegation.context.append"
    @test_throws JuliaForever5.CodexError JuliaForever5.codexvoiceevent((type="error",), identity, caption)

    call(voice, sdp) = (; id="rtc_fixture", answer=offer, headers=Pair{String,String}[])
    connect(callback, url; kwargs...) = error("Cancelled call must not connect")
    @test voice(offer, identity, caption, () -> true, () -> false; call, connect) === voice
end

@testset "Provider shared encoders" begin
    chunk = (; choices=((index=1, delta=(content="ignored",)), (index=0, delta=(content="visible", refusal="refusal", tool_calls=((index=0, var"function"=(arguments="{}",)),)))))
    @test [(delta.kind, delta.text) for delta in JuliaForever5.streamdeltas(JuliaForever5.Chat(), chunk)] == [(:text, "visible"), (:text, "refusal"), (:arguments, "{}")]
    @test only(JuliaForever5.streamresponse(JuliaForever5.Chat(), (chunk,)).choices).message.content == "visible"
    gemini = (; candidates=((index=1, content=(parts=((text="ignored",),),)), (index=0, content=(parts=((text="reason", thought=true), (text="visible",)),))))
    @test [(delta.kind, delta.text) for delta in JuliaForever5.streamdeltas(JuliaForever5.Gemini(), gemini)] == [(:reasoning, "reason"), (:text, "visible")]
    @test only(JuliaForever5.streamresponse(JuliaForever5.Gemini(), (gemini,)).candidates).content.parts == ((text="reason", thought=true), (text="visible",))
end

@testset "Atomic authorization first winner" begin
    statuses = [begin
        callback = JuliaForever5.chatgptcallback("state")
        request = JuliaForever5.HTTP.Request("GET", "/auth/callback?state=state&code=code&client_id=client")
        replies = fetch.([Threads.@spawn(callback.handler(request)) for _ in 1:32])
        (count(reply -> reply.status == 200, replies), count(reply -> reply.status == 409, replies), fetch(callback.result).code)
    end for _ in 1:25]
    @test all(==((1, 31, "code")), statuses)
end

@testset "Web rendering and publication outcomes" begin
    JuliaForever5.loadwebviews!()
    html = JuliaForever5.html(JuliaForever5.webexternal("https://example.com", "<&"))
    @test occursin("&lt;&amp;", html)
    @test occursin("rel='noopener noreferrer'", html)
    @test !occursin("<script", JuliaForever5.html(JuliaForever5.webexternal("javascript:alert(1)", "<script>")))
    @test !occursin("href", JuliaForever5.html(JuliaForever5.webexternal("javascript:alert(1)", "link")))
    @test_throws ArgumentError JuliaForever5.Web(identity).configure(:component, true)
    session = merge(JuliaForever5.emptywebsession("main"), (; title="Current title"))
    snapshot = (; active="main", sessions=(session,), model=(; id="", protocol=""), components=())
    @test JuliaForever5.webviews(snapshot).title == "Current title"
    @test JuliaForever5.webviews(merge(snapshot, (; active="missing"))).title == "missing"
    interface = JuliaForever5.Web(identity; snapshot=Returns(snapshot))
    interface.projections["main"] = merge(session, (; title="Stale title"))
    @test only(JuliaForever5.websnapshot(interface).sessions).title == "Current title"
    publications = Tuple[]
    unavailable = JuliaForever5.Cloudflare(joinpath(tempdir(), "jf-missing-cloudflared-$(JuliaForever5.uuid4())"))("http://127.0.0.1", (url, status) -> push!(publications, (url, status)))
    @test unavailable isa JuliaForever5.WebPublication
    @test unavailable.link === nothing
    @test unavailable.status == "Cloudflare unavailable"
    @test last(publications) == (nothing, unavailable.status)
end

@testset "Shared command palette" begin
    expected = (
        ("/new ", "Start a new session"), ("/switch ", "Switch to a session"),
        ("/fork ", "Branch the current history"), ("/resume ", "Restore saved history"),
        ("/model ", "Choose a model"), ("/thinking ", "Set thinking effort"),
        ("/skills ", "Select instruction resources"), ("/agents", "Inspect running agents"),
        ("/cancel", "Stop the selected run"), ("/compact ", "Append a context summary"),
        ("/settings", "Inspect model mergesettings"), ("/fastmodel ", "Set the Fast model"),
        ("/fastthinking ", "Set Fast thinking effort"), ("/themes", "Choose a theme"),
        ("/reset-ui", "Clear display overrides"), ("/help", "Show available commands"),
    )
    @test Tuple((entry.value, entry.description) for entry in JuliaForever5.WEBCOMMANDS) == expected
    @test all(entry -> entry.name == strip(entry.value), JuliaForever5.WEBCOMMANDS)
end
