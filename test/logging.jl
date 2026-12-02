@testset "Project diagnostics record shell errors, cancellation and continuation" begin
    mktempdir() do directory
        path = joinpath(directory, "events.jsonl")
        records() = map(JF.jsoninput, readlines(path))
        entered, release = Channel{Nothing}(1), Channel{Nothing}(1)
        inference = (request, emit) -> begin
            event = last(request.history)
            if event isa UserMessage
                if event.content == "private chart request"
                    emit(StreamDelta(:text, "private delta"))
                    return ToolRequests((ToolCall(:search, :shell,
                        (command="printf private-stdout; printf private-stderr >&2; exit 1",)),))
                elseif event.content == "break"
                    error("private exception text")
                elseif event.content == "hold"
                    put!(entered, nothing)
                    take!(release)
                end
            end
            FinalResponse("private reply")
        end
        plugins = merge(baseplugins(; root=directory), (; provider=inference, authentication=Returns(()), logging=JF.RunLog(path)))
        host = Host(AgentSpec(; plugins))
        chart = submit(host, "private chart request")
        completed = fetch(chart)
        result = only(only(filter(event -> event isa ToolsCompleted, completed.history)).results)
        @test result.value == (; error="Shell command failed", exitcode=1, signal=0, stdout="private-stdout", stderr="private-stderr")
        @test last(completed.history) isa FinalResponse
        @test submit(host, "/cancel") == "No active run to stop."

        failed = submit(host, "break")
        @test_throws TaskFailedException fetch(failed)
        notices = [take!(host.events) for _ in Iterators.takewhile(isready, Iterators.repeated(host.events))]
        @test any(notice -> notice.kind === :failed && notice.run === failed.id, notices)
        continued = submit(host, "continue")
        @test length(fetch(continued).history) == length(completed.history) + 3
        @test fetch(continued).history[end - 1].content == "continue"

        active = submit(host, "hold")
        take!(entered)
        queued = submit(host, "wait for previous")
        @test timedwait(() -> any(record -> record.run == string(queued.id) && record.event == "run_waiting", records()), 10) === :ok
        @test submit(host, "/cancel") == "Stopping at the next action boundary."
        put!(release, nothing)
        fetch(active)
        fetch(queued)

        entries = records()
        chartlog = filter(entry -> entry.run == string(chart.id), entries)
        @test [entry.event for entry in chartlog] == [
            "started", "run_active", "commit", "provider_started", "provider_first_delta", "provider_finished",
            "commit", "tool_started", "tool_failed", "commit", "provider_started", "provider_finished", "commit",
            "run_ended", "finished", "cancel_ignored",
        ]
        shell = only(filter(entry -> entry.event == "tool_failed", chartlog))
        @test (shell.session, shell.tool, shell.call_id, shell.exitcode) == ("main", "shell", "search", 1)
        @test shell.duration_ms >= 0
        fatal = only(filter(entry -> entry.run == string(failed.id) && entry.event == "run_failed", entries))
        @test fatal.error_type == "ErrorException"
        @test !isempty(fatal.stack)
        resumed = only(filter(entry -> entry.run == string(continued.id) && entry.event == "run_active", entries))
        @test resumed.predecessor_failed && resumed.predecessor == string(failed.id)
        for handle in (active, queued)
            runlog = filter(entry -> entry.run == string(handle.id), entries)
            @test count(entry -> entry.event == "cancel_requested", runlog) == 1
            @test only(filter(entry -> entry.event == "run_ended", runlog)).outcome == "stopped"
        end
        @test all(entry -> entry.unix_time > 0 && entry.pid == getpid(), entries)
        @test stat(path).mode & 0o077 == 0
        @test !occursin("private", read(path, String))
    end
end
