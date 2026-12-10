cliprint(output, line) = lock(stream -> println(stream, line), output)
cliprint(output, notice::Notice) = cliprint(output, JSON.json(noticeview(notice)))
cliinputs(submit, input) = Iterators.takewhile(value -> !(value isa Val{:quit}), (submit(line) for line in eachline(input)))

function launchcli(submit; input=stdin, output=stdout, events=nothing)
    stream = Base.Lockable(output)
    Threads.@spawn cliwait(stream, cliinputs(submit, input), events)
end

function cliwait(output, inputs, ::Nothing)
    readers = Task[]
    for value in inputs
        if value isa RunHandle
            push!(readers, Threads.@spawn foreach(notice -> cliprint(output, notice), value.events))
        else
            cliprint(output, value)
        end
    end
    foreach(wait, readers)
end

function cliwait(output, inputs, events::Channel)
    condition = Threads.Condition()
    started, finished, submitted = Set{Symbol}(), Set{Symbol}(), Set{Symbol}()
    Threads.@spawn for notice in events
        cliprint(output, notice)
        lock(condition) do
            notice.kind === :started && push!(started, notice.run)
            notice.kind in (:finished, :failed) && push!(finished, notice.run)
            notify(condition)
        end
    end
    for value in inputs
        value isa RunHandle ? push!(submitted, value.id) : cliprint(output, value)
    end
    lock(condition) do
        while !(submitted ⊆ finished && started ⊆ finished)
            wait(condition)
        end
    end
end

builtin!(:cli, _ -> launchcli; name="Command line", description="Launch line-oriented input and output.", category="Interfaces")
