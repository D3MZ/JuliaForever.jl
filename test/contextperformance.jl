using Test

@testset "Context reduction preserves chronological semantics" begin
    first = UserMessage("Original question")
    answer = FinalResponse("Original answer")
    followup = UserMessage("Continue")
    @test contexthistory(()) == ()
    @test contexthistory((first, answer, followup)) === (first, answer, followup)
    @test contexthistory((ContextChanged("Only summary"),)) == (UserMessage("Only summary"),)
    @test contexthistory((first, ContextChanged("First summary"), answer, ContextChanged("Last summary"), followup)) == (UserMessage("Last summary"), followup)
    @test contexthistory((ContextChanged("First summary"), ContextChanged("Last summary"))) == (UserMessage("Last summary"),)

    transition(event) = event isa ContextChanged ? Returns((UserMessage(event.content),)) : prefix -> (prefix..., event)
    for history in ((), (first,), (first, answer), (first, ContextChanged("Summary"), followup), (ContextChanged("First"), answer, ContextChanged("Second"), followup))
        composed = ∘(reverse(map(transition, history))..., identity)(())
        @test contexthistory(history) == composed
    end
end

@testset "Context projection preserves mixed events and original history" begin
    content = ["text", "attachment"]
    request = UserMessage(content)
    calls = ToolRequests((ToolCall(:inspect, :julia, (; code="1 + 1")),); content="Inspecting")
    results = ToolsCompleted((ToolResult(:inspect, Dict("value" => 2)),))
    response = FinalResponse((; value=2); native=(; protocol=:chat, blocks=()))
    history = (request, calls, results, response)
    session = Session(:projection, history)
    projected = contexthistory(session.history)
    @test projected === history
    @test projected[1].content === content
    @test projected[3].results[1].value === results.results[1].value

    summary = (; text="Retained facts", images=("reference",))
    changed = compact(session, summary)
    restored = contexthistory((changed.history..., request, calls, results, response))
    @test restored == (UserMessage(summary), request, calls, results, response)
    @test session.history === history
    @test changed.history[1:length(history)] === history
    @test last(changed.history) == ContextChanged(summary)
end

@testset "Long histories retain the suffix after the final context change" begin
    for count in (40, 80, 160, 640)
        events = Event[UserMessage("Message $index") for index in 1:count]
        history = Tuple(events)
        @test contexthistory(history) === history
        events[count ÷ 4] = ContextChanged("Earlier summary")
        events[count ÷ 2] = ContextChanged("Latest summary")
        compacted = contexthistory(Tuple(events))
        @test length(compacted) == count ÷ 2 + 1
        @test first(compacted) == UserMessage("Latest summary")
        @test Tuple(compacted[index] for index in 2:length(compacted)) === Tuple(events[count ÷ 2 + 1:end])
        @test length(history) == count
    end
end
