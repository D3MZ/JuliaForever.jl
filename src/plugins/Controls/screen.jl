mutable struct ScreenRequest
    chat::Symbol
    command::String
    ready::Base.Event
    result::String
end

screens(state, client) = ((id, item) for ((target, id), item) in state.screens if target == client)

function Base.put!(item::ScreenRequest, text)
    item.result = text
    notify(item.ready)
end

function capture(context::Conversation, run, command)
    (; host, chat, client) = context
    key = (client, uuid4())
    item = ScreenRequest(chat, command, Base.Event(), "")
    inbox = run.handle.inbox
    lock(host.state) do state
        lock(waits -> push!(waits, item.ready), inbox.waits)
        state[].screens[key] = item
        changed!(host, chat)
    end
    timer = Timer(_ -> notify(item.ready), settings(host).controls.screen_timeout_seconds)
    try
        isactive(run) && wait(item.ready)
        item.result
    finally
        close(timer)
        lock(host.state) do state
            lock(waits -> delete!(waits, item.ready), inbox.waits)
            delete!(state[].screens, key)
            changed!(host, chat)
        end
    end
end
