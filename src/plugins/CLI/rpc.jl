const RPC_USAGE = """
One JSON object per line. Example: {"id":1,"type":"prompt","message":"Review this project"}
Responses: {id,type:"response",command,data}. A prompt returns {session,run,queued} before streaming.
Events: {type:"event",session,run,kind,value}. Match run until finished {status,response} or failed {status,error}. EOF drains runs.
Commands: get_state, get_messages, get_tools, get_available_models, new_session [session], switch_session session,
          prompt message, abort [run], set_model model, set_thinking_level level. Failures exit nonzero with diagnostics on stderr."""

struct RPC{H,O}
    host::H
    output::O
end

function record(io, frame)
    JSON.print(io, frame)
    println(io)
    flush(io)
end

eventrecord(event::Event) = (; type=nameof(typeof(event)), content=eventtext(event))
eventrecord(event::ToolRequests) = (; type=:ToolRequests, event.content, event.calls)
eventrecord(event::ToolsCompleted) = (; type=:ToolsCompleted, results=map(result -> (; result.id, output=tooloutput(result.value)), event.results))

frame(handle, notice, kind) = noticevalue(kind, notice.value)
frame(handle, notice, ::Val{:started}) = (; session=notice.chat, run=notice.run)
frame(handle, notice, ::Val{:commit}) = (; events=map(eventrecord, notice.value.events))
function frame(handle, notice, ::Val{:finished})
    result = fetch(handle.result)
    (; result.status, result.response)
end

frame(handle, notice, ::Val{:failed}) = (; status=notice.kind, error=notice.value)

function publish!(rpc::RPC, notice, value; kind=notice.kind)
    event = (; type=:event, session=notice.chat, notice.run, kind, value)
    lock(stream -> record(stream, event), rpc.output)
end

function stream(rpc::RPC, events, mode)
    active = Dict{Symbol,RunHandle}()
    for notice in events
        if mode !== Val(:exec)
            notice.kind === :started && (active[notice.run] = notice.value)
            if haskey(active, notice.run)
                handle = active[notice.run]
                publish!(rpc, notice, frame(handle, notice, Val(notice.kind)))
                if notice.kind === :started && notice.chat !== handle.session
                    publish!(rpc, notice, (; events=map(eventrecord, handle.initial.history)); kind=:commit)
                elseif notice.kind in (:finished, :failed)
                    delete!(active, notice.run)
                end
            end
        end
    end
end

prompt!(host, message) = submit(host, UserMessage(message))

function request!(host, ::Val{:prompt}, request)
    handle = prompt!(host, request.message)
    (; session=owner(host, handle.session), run=handle.id, handle.queued)
end

function request!(host, ::Val{:get_state}, request)
    state = hoststate(host)
    model = state.agent.settings.model
    runs = [(; run=h.id, session=owner(state, h.session), status=runstate(h)) for h in agents(state)]
    (; version=APP_VERSION, session=state.active, sessions=map(session -> session.id, conversations(state)),
       provider=model.protocol, model.model, model.thinking, runs)
end

function request!(host, ::Val{:get_messages}, request)
    state = hoststate(host)
    [eventrecord(event) for event in events(state, state.sessions[state.active])]
end

function request!(host, ::Val{:get_tools}, request)
    state = hoststate(host)
    agent = chatagent(state.agent, host, state, state.sessions[state.active])
    toolcatalog(agent.capabilities)
end

request!(host, ::Val{:get_available_models}, request) = modelcatalogue(hoststate(host).agent).entries
request!(host, ::Val{:new_session}, request) = (; session=dispatchcommand(host, nothing, Val(:new), get(request, :session, "")).id)
request!(host, ::Val{:switch_session}, request) = (; session=dispatchcommand(host, nothing, Val(:switch), request.session).id)
request!(host, ::Val{:abort}, request) = abort!(host, get(request, :run, nothing))
request!(host, ::Val{:set_model}, request) = dispatchcommand(host, nothing, Val(:model), request.model)
request!(host, ::Val{:set_thinking_level}, request) = dispatchcommand(host, nothing, Val(:thinking), request.level)

abort!(host, ::Nothing) = dispatchcommand(host, nothing, Val(:cancel), "")
function abort!(host, run)
    handle = only(h for h in agents(hoststate(host)) if string(h.id) == run)
    stop!(handle)
    (; run, session=owner(host, handle.session))
end

function execute!(rpc, ::Val{:rpc}, ::Tuple{}, input, output)
    for line in eachline(input)
        request = jsoninput(line)
        lock(rpc.output) do stream
            data = request!(rpc.host, Val(Symbol(request.type)), request)
            record(stream, (; id=get(request, :id, nothing), type=:response, command=request.type, data))
        end
    end
    0
end
