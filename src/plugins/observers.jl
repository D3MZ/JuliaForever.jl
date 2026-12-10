"""Subscribe to future host notices without consuming another interface's stream."""
function subscribe(host::Host)
    events = Channel{Notice}(Inf)
    updatehost(host, state -> merge(state, (; observers=(get(state, :observers, ())..., events))))
    events
end

"""Detach a subscription and release its waiting reader; queued notices remain readable."""
function unsubscribe!(host::Host, events::Channel)
    request(host.state) do value
        value[] = merge(value[], (; observers=filter(!isequal(events), get(value[], :observers, ()))))
        close(events)
    end
    nothing
end

function publishhost(host::Host, notice::Notice)
    request(host.state) do value
        observers = filter(isopen, get(value[], :observers, ()))
        value[] = merge(value[], (; observers))
        put!(host.events, notice)
        foreach(events -> put!(events, notice), observers)
    end
    notice
end
