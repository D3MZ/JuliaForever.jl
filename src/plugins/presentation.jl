eventtext(event::UserMessage) = string(event.content)
eventtext(event::UserMessage{AttachedMessage}) = event.content.text
eventtext(event::FinalResponse) = string(event.content)
eventtext(event::ActionResult) = "$(event.id): $(tooloutput(event.value))"
eventtext(event::ActionResult{<:RunResult}) = "$(event.value.run): $(something(event.value.error, event.value.response, event.value.status))"
eventtext(event::Failure) = event.message
eventtext(event::ToolRequests) = join((event.content, ("$(call.name)($(call.arguments))" for call in event.calls)...), "\n")
eventtext(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "\n")
eventtext(event::Event) = sprint(show, event)

eventlabel(::UserMessage) = "You"
eventlabel(::FinalResponse) = "Assistant"
eventlabel(::ActionResult) = "Action result"
eventlabel(::Failure) = "Run error"
eventlabel(::ToolRequests) = "Tool requests"
eventlabel(::ToolsCompleted) = "Tool results"
eventlabel(event::Event) = string(nameof(typeof(event)))

eventlines(event::Event) = (eventlabel(event), eventtext(event), "")
plainview(session::Session) = join(Iterators.flatten(eventlines.(session.history)), "\n")
const JSONEvent = @NamedTuple{type::String,content::String}
jsonevent(event::Event) = (; type=string(nameof(typeof(event))), content=eventtext(event))
jsonview(session::Session) = (; session=string(session.id), events=JSONEvent[jsonevent(session.history[i]) for i in 1:length(session.history)])
function terminalview(session::Session; draft="", status="", usage=nothing, account=nothing)
    reply = findlast(event -> event isa FinalResponse, session.history)
    (; session=session.id, terminalhistory(session.history)..., streaming="", draft=String(draft),
       status=String(status), usage, account, report=terminalreport(session.history), lastreply=reply === nothing ? "" : eventtext(session.history[reply]),
       labels=Dict{CardKey,String}(), expanded=Set{ActivityKey}(), clocks=Dict{GroupKey,ActivityClock}(),
       compaction=nothing, outbox=Pair{Symbol,String}[], pending=Symbol[])
end

noticevalue(::Val{:started}, handle) = (; session=string(handle.session), run=string(handle.id))
noticevalue(::Val{:account}, account) = (; cost=cost(account))
noticevalue(::Val{:commit}, commit) = jsonview(restore(commit))
noticevalue(::Val{:finished}, session) = jsonview(session)
noticevalue(::Val{:delta}, delta) = (; kind=string(delta.kind), text=delta.text)
noticevalue(::Val, value) = string(value)
noticeview(notice::Notice) = (; session=string(notice.session), run=string(notice.run), kind=string(notice.kind), value=noticevalue(Val(notice.kind), notice.value))
