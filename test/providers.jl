using HTTP, JSON
using JuliaForever5: Model, Authentication, authheaders, requestbody, requesturl, responseevent, streamresponse, streamdeltas, provider

const providertools = (ToolSpec(:double, "Double a number", (type="object", properties=(x=(type="number",),), required=("x",)), identity),)
providerrequest(protocol; history=(UserMessage("Double 7"),), endpoint=JuliaForever5.defaultendpoint(Val(protocol))) = (model=Model(; protocol, endpoint, model="fixture"), history=history, system="Be precise.", tools=providertools, headers=(), options=(;))

const chatstream = (
    (choices=((index=0, delta=(role="assistant", content="The ")),),),
    (choices=((index=0, delta=(content="answer. ", tool_calls=((index=0, id="call_one", type="function", var"function"=(name="double", arguments="{\"x\":")),))),),),
    (choices=((index=0, delta=(reasoning_content="brief thought", tool_calls=((index=0, var"function"=(arguments="7}",)),))),),),
    (choices=((index=0, delta=(;), finish_reason="tool_calls"),),),
    (choices=(), usage=(prompt_tokens=12, completion_tokens=4, prompt_tokens_details=(cached_tokens=5,), completion_tokens_details=(reasoning_tokens=1,)))
)

const responseoutput = (
    (type="reasoning", id="rs_one", summary=(), encrypted_content="opaque-reasoning"),
    (type="function_call", id="fc_one", call_id="call_one", name="double", arguments="{\"x\":7}", status="completed")
)
const responsesstream = (
    (type="response.created", response=(id="resp_one",)),
    (type="response.reasoning_summary_text.delta", delta="brief thought"),
    (type="response.function_call_arguments.delta", delta="{\"x\":7}"),
    (type="response.completed", response=(output=responseoutput, usage=(input_tokens=12, output_tokens=4, input_tokens_details=(cached_tokens=5,), output_tokens_details=(reasoning_tokens=1,))))
)

const anthropicstream = (
    (type="message_start", message=(usage=(input_tokens=10, cache_read_input_tokens=3, cache_creation_input_tokens=2, output_tokens=0),)),
    (type="content_block_start", index=0, content_block=(type="thinking", thinking="", signature="")),
    (type="content_block_delta", index=0, delta=(type="thinking_delta", thinking="brief thought")),
    (type="content_block_delta", index=0, delta=(type="signature_delta", signature="opaque-signature")),
    (type="content_block_stop", index=0),
    (type="content_block_start", index=1, content_block=(type="tool_use", id="call_one", name="double", input=(;))),
    (type="content_block_delta", index=1, delta=(type="input_json_delta", partial_json="{\"x\":")),
    (type="content_block_delta", index=1, delta=(type="input_json_delta", partial_json="7}")),
    (type="content_block_stop", index=1),
    (type="content_block_start", index=2, content_block=(type="text", text="")),
    (type="content_block_delta", index=2, delta=(type="text_delta", text="The answer.")),
    (type="content_block_stop", index=2),
    (type="message_delta", usage=(output_tokens=4, output_tokens_details=(thinking_tokens=1,))),
    (type="message_stop",)
)

const geministream = (
    (candidates=((content=(role="model", parts=((thought=true, text="brief thought", thoughtSignature="opaque-signature"),)),),),),
    (candidates=((content=(role="model", parts=((functionCall=(name="double", args=(x=7,)), thoughtSignature="tool-signature"),)),),),),
    (candidates=((content=(role="model", parts=((text="The answer.",),)),),), usageMetadata=(promptTokenCount=12, candidatesTokenCount=4, cachedContentTokenCount=5, thoughtsTokenCount=1))
)

@testset "Provider protocols preserve tool and native history" begin
    for (protocol, chunks, output) in ((:chat, chatstream, 4), (:responses, responsesstream, 4), (:anthropic, anthropicstream, 4), (:gemini, geministream, 5))
        @testset "$protocol" begin
            reply = responseevent(Val(protocol), streamresponse(Val(protocol), chunks))
            @test reply isa ToolRequests
            @test only(reply.calls).name === :double
            @test only(reply.calls).arguments == (x=7,)
            @test reply.usage.output == output
            @test reply.native.protocol === protocol
            history = (UserMessage("Double 7"), reply, ToolsCompleted((ToolResult(only(reply.calls).id, 14),)))
            request = providerrequest(protocol; history)
            body = requestbody(request)
            @test JuliaForever5.jsoninput(JSON.json(body)) isa NamedTuple
            @test occursin("opaque-", JSON.json(body)) || protocol === :chat
            @test occursin("14", JSON.json(body))
            @test any(delta -> delta.kind === :reasoning, Iterators.flatten(streamdeltas(Val(protocol), chunk) for chunk in chunks))
        end
    end

    chatreply = responseevent(Val(:chat), streamresponse(Val(:chat), chatstream))
    @test chatreply.content == "The answer. "
    @test chatreply.usage == (input=12, output=4, cached=5, reasoning=1)
    @test chatreply.native.blocks[1].reasoning_content == "brief thought"
    @test !haskey(only(chatreply.native.blocks[1].tool_calls), :index)
    @test requestbody(providerrequest(:chat; history=(chatreply,))).messages[2] === only(chatreply.native.blocks)

    responsesreply = responseevent(Val(:responses), streamresponse(Val(:responses), responsesstream))
    @test requestbody(providerrequest(:responses; history=(responsesreply,))).input === responseoutput
    @test requestbody(providerrequest(:responses)).include == ("reasoning.encrypted_content",)

    anthropicreply = responseevent(Val(:anthropic), streamresponse(Val(:anthropic), anthropicstream))
    @test anthropicreply.native.blocks[1].content[1].signature == "opaque-signature"
    @test anthropicreply.usage.input == 15
    @test anthropicreply.usage.cached == 3

    geminireply = responseevent(Val(:gemini), streamresponse(Val(:gemini), geministream))
    @test geminireply.content == "The answer."
    @test geminireply.native.blocks[1].parts[2].thoughtSignature == "tool-signature"
    @test only(geminireply.calls).id === :call_2
    @test requestbody(providerrequest(:gemini; history=(geminireply,))).contents[1] === only(geminireply.native.blocks)

    final = responseevent(Val(:chat), (choices=((message=(role="assistant", content="14"),),), usage=(;)))
    @test final isa FinalResponse
    @test final.content == "14"
    @test requestbody(merge(providerrequest(:chat), (options=(temperature=0.25,),))).temperature == 0.25

    refusal = responseevent(Val(:chat), (choices=((message=(role="assistant", content=nothing, tool_calls=nothing, refusal="Declined."),),), usage=nothing))
    @test refusal.content == "Declined."
    responseful = responseevent(Val(:responses), (output=((type="message", content=((type="refusal", refusal="Declined."),)),), usage=(;)))
    @test responseful.content == "Declined."
    candidates = ((candidates=((index=0, content=(parts=((text="first",),),)), (index=1, content=(parts=((text="second",),),))),),)
    @test responseevent(Val(:gemini), streamresponse(Val(:gemini), candidates)).content == "first"
    @test only(streamdeltas(Val(:gemini), only(candidates))).text == "first"
end

@testset "Protocol changes preserve portable tool history" begin
    reply = responseevent(Val(:responses), streamresponse(Val(:responses), responsesstream))
    history = (UserMessage("Double 7"), reply, ToolsCompleted((ToolResult(:call_one, 14),)))
    anthropic = requestbody(providerrequest(:anthropic; history))
    @test only(anthropic.messages[2].content) == (type="tool_use", id="call_one", name="double", input=(x=7,))
    @test only(anthropic.messages[3].content).tool_use_id == "call_one"
    gemini = requestbody(providerrequest(:gemini; history))
    @test only(gemini.contents[2].parts).thoughtSignature == "skip_thought_signature_validator"
    @test only(gemini.contents[2].parts).functionCall == (id="call_one", name="double", args=(x=7,))
    @test only(gemini.contents[3].parts).functionResponse.id == "call_one"
    @test !occursin("opaque-reasoning", JSON.json(gemini))
    @test requestbody(providerrequest(:responses; history)).input[2] === first(reply.native.blocks)

    imported = ToolRequests(reply.calls; native=(protocol=:anthropic, blocks=()))
    responses = requestbody(providerrequest(:responses; history=(imported,)))
    @test only(responses.input).type == "function_call"
    parameterless = responseevent(Val(:gemini), (candidates=((content=(role="model", parts=((functionCall=(id="status", name="agents"), thoughtSignature="native-signature"),)),),),))
    @test only(parameterless.calls).arguments == (;)
    @test only(requestbody(providerrequest(:gemini; history=(parameterless,))).contents) === only(parameterless.native.blocks)
end

@testset "Usage includes provider reasoning and tool prompts" begin
    gemini = JuliaForever5.normalizedusage(Val(:gemini), (promptTokenCount=10, toolUsePromptTokenCount=3, candidatesTokenCount=2, thoughtsTokenCount=8, cachedContentTokenCount=4, totalTokenCount=23))
    @test gemini == (input=13, output=10, cached=4, reasoning=8)
    history = (FinalResponse("Answer"; usage=gemini),)
    @test usage((; history, prices=(input=2, cached=0.5, output=4))).cost == 60 / 1_000_000
    @test !limits((; history, turns=Inf, tokens=22))
    anthropic = responseevent(Val(:anthropic), streamresponse(Val(:anthropic), anthropicstream))
    @test anthropic.usage.reasoning == 1
    @test anthropic.usage.output == 4
end

@testset "Independent authentication" begin
    @test authheaders(Authentication(protocol=:none)) == ()
    @test authheaders(Authentication(protocol=:responses, token="fixture")) == ("Authorization" => "Bearer fixture",)
    @test authheaders(Authentication(protocol=:anthropic, token="fixture")) == ("x-api-key" => "fixture", "anthropic-version" => "2023-06-01")
    @test authheaders(Authentication(protocol=:gemini, token="fixture")) == ("x-goog-api-key" => "fixture",)
    withenv("JF5_TEST_CREDENTIAL" => "fixture") do
        @test authheaders(Authentication(environment="JF5_TEST_CREDENTIAL")) == ("Authorization" => "Bearer fixture",)
    end
end

@testset "Actual HTTP SSE transport" begin
    requests = Channel{String}(1)
    wire = join(("data: " * JSON.json(chunk) * "\n\n" for chunk in chatstream)) * "data: [DONE]\n\n"
    server = HTTP.serve!("127.0.0.1", 0) do request
        put!(requests, String(copy(request.body)))
        HTTP.Response(200; headers=["Content-Type" => "text/event-stream"], body=wire)
    end
    deltas = StreamDelta[]
    reply = provider(providerrequest(:chat; endpoint="http://127.0.0.1:$(HTTP.port(server))"), delta -> push!(deltas, delta))
    sent = JuliaForever5.jsoninput(take!(requests))
    @test reply.content == "The answer. "
    @test only(reply.calls).arguments == (x=7,)
    @test sent.stream
    @test only(sent.tools).var"function".name == "double"
    @test map(delta -> (delta.kind, delta.text), deltas) == [(:text, "The "), (:text, "answer. "), (:arguments, "{\"x\":"), (:reasoning, "brief thought"), (:arguments, "7}")]
    HTTP.forceclose(server)
end
