function subscribe(host)
    events = Channel{Notice}(Inf)
    lock(_ -> push!(host.observers, events), host.state)
    events
end

function unsubscribe!(host, events)
    lock(host.state) do _
        filter!(!isequal(events), host.observers)
        close(events)
    end
    events
end

function publishhost!(host, notice)
    lock(host.state) do _
        put!(host.events, notice)
        foreach(events -> put!(events, notice), host.observers)
    end
    notice
end
