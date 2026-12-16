function cliprint(output, line)
    lock(stream -> println(stream, line), output)
    line
end
cliprint(output, notice::Notice) = cliprint(output, JSON.json(noticeview(notice)))
cliinputs(submit, input) = Iterators.takewhile(value -> !(value isa Val{:quit}), (submit(line) for line in eachline(input)))

function launchcli(submit; input=stdin, output=stdout, events=nothing)
    stream = Lockable(output)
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
    output
end

function cliwait(output, inputs, events::Channel)
    condition = Threads.Condition()
    started, finished = Set{Symbol}(), Set{Symbol}()
    submitted = RunHandle[]
    Threads.@spawn for notice in events
        cliprint(output, notice)
        lock(condition) do
            notice.kind === :started && push!(started, notice.run)
            notice.kind in (:finished, :failed) && push!(finished, notice.run)
            notify(condition)
        end
    end
    for value in inputs
        value isa RunHandle ? push!(submitted, value) : cliprint(output, value)
    end
    foreach(wait, submitted)
    lock(condition) do
        while !(all(handle -> handle.id in finished, submitted) && started ⊆ finished)
            wait(condition)
        end
    end
    output
end

struct CLI <: Component end
implementation(::CLI) = launchcli

componentcategory(::Type{CLI}) = "Interfaces"
componenttitle(::Type{CLI}) = "Command line"

include("rpc.jl")
include("execution.jl")
