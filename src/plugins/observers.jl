function subscribe(host)
    events = Channel{Notice}(Inf)
    updatehost(host, state -> merge(state, (; observers=(get(state, :observers, ())..., events))))
    events
end

function unsubscribe!(host, events)
    lock(host.state) do value
        value[] = merge(value[], (; observers=filter(!isequal(events), get(value[], :observers, ()))))
        close(events)
    end
    events
end

function publishhost(host, notice)
    lock(host.state) do value
        observers = filter(isopen, get(value[], :observers, ()))
        value[] = merge(value[], (; observers))
        put!(host.events, notice)
        foreach(events -> put!(events, notice), observers)
    end
    notice
end
