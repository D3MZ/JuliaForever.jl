"""A task owns the state; requests run in their caller's dynamic scope."""
mutable struct Mailbox{T}
    inbox::Channel{Tuple{Base.RefValue{Any},Channel{Any}}}
    owner::Task
end

function replymail((callback, response))
    operation = callback[]
    callback[] = nothing
    result = try
        Returns(Base.invokelatest(operation))
    catch exception
        () -> throw(exception)
    end
    put!(response, result)
    nothing
end

function Mailbox(value)
    owner = Ref{Task}()
    inbox = Channel{Tuple{Base.RefValue{Any},Channel{Any}}}(32; taskref=owner, spawn=true) do inbox
        task_local_storage(inbox, value)
        try
            for message in inbox
                replymail(message)
            end
        finally
            close(inbox)
            while isready(inbox)
                close(last(take!(inbox)), InvalidStateException("Mailbox owner stopped before replying", :closed))
            end
        end
    end
    mailbox = Mailbox{typeof(value)}(inbox, owner[])
    finalizer(mailbox) do mailbox
        Threads.@spawn close(mailbox.inbox)
    end
    mailbox
end

function request(f, mailbox::Mailbox{T}) where T
    inbox = mailbox.inbox
    current_task() === mailbox.owner && return f(task_local_storage(inbox)::T)
    response = Channel{Any}(1)
    operation = Ref{Any}(Base.ScopedValues.ScopedThunk(() -> f(task_local_storage(inbox)::T)))
    GC.@preserve mailbox begin
        put!(inbox, (operation, response))
        take!(response)()
    end
end

Base.isopen(mailbox::Mailbox) = isopen(mailbox.inbox)

function Base.close(mailbox::Mailbox)
    close(mailbox.inbox)
    current_task() === mailbox.owner || wait(mailbox.owner)
    nothing
end
