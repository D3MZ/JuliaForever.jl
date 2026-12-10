cliprint(output, line) = request(state -> println(state.stream, line), output)
cliprint(output, notice::Notice) = cliprint(output, JSON.json(noticeview(notice)))
cliinputs(submit, input) = Iterators.takewhile(value -> !(value isa Val{:quit}), (submit(line) for line in eachline(input)))

function launchcli(submit; input=stdin, output=stdout, events=nothing)
    stream = Mailbox((; stream=output, pending=Set{Symbol}(), finished=Set{Symbol}()))
    Threads.@spawn cliwait(stream, cliinputs(submit, input), events)
end

function cliread(output, handle::RunHandle)
    try
        foreach(notice -> cliprint(output, notice), handle.events)
    finally
        @sync for child in request(children -> collect(values(children)), handle.children)
            Threads.@spawn cliread(output, child)
        end
    end
end

function cliwait(output, inputs, ::Nothing)
    try
        @sync for value in inputs
            if value isa RunHandle
                Threads.@spawn cliread(output, value)
            else
                cliprint(output, value)
            end
        end
    finally
        close(output)
    end
end

# The supplied event stream belongs to its caller; its listener lives until closure.
function cliwait(output, inputs, events::Channel)
    changed = Channel{Nothing}(1)
    reader = Threads.@spawn for notice in events
        request(output) do state
            cliprint(output, notice)
            notice.kind === :started && push!(state.pending, notice.run)
            notice.kind in (:finished, :failed) && push!(state.finished, notice.run)
        end
        isready(changed) || put!(changed, nothing)
    end
    bind(changed, reader)
    for value in inputs
        value isa RunHandle ? request(state -> push!(state.pending, value.id), output) : cliprint(output, value)
    end
    while !request(state -> state.pending ⊆ state.finished, output)
        take!(changed)
    end
end

builtin!(:cli, _ -> launchcli; name="Command line", description="Launch line-oriented input and output.", category="Interfaces")
