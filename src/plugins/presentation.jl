eventtext(event::Union{UserMessage,FinalResponse}) = string(event.content)
eventtext(event::UserMessage{AttachedMessage}) = event.content.text
eventtext(event::ActionResult) = tooloutput(replyvalue(event.value))
eventtext(event::Failure) = event.message
eventtext(event::ToolRequests) = join((event.content, ("$(call.name)($(call.arguments))" for call in event.calls)...), "\n")
eventtext(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "\n")
eventtext(event::Event) = sprint(show, event)

eventlabel(::UserMessage) = "You"
eventlabel(::FinalResponse) = "Assistant"
eventlabel(::Failure) = "Run error"
eventlabel(::ToolRequests) = "Tool requests"
eventlabel(::ToolsCompleted) = "Tool results"
eventlabel(event::Event) = string(nameof(typeof(event)))

eventparts(event::Event) = (eventlabel(event), eventtext(event))
eventparts(event::ActionResult) = (eventtext(event),)
eventlines(event) = (eventparts(event)..., "")
plainview(session) = join(Iterators.flatten(eventlines.(session.history)), "\n")
const JSONEvent = @NamedTuple{type::String,content::String,prose::String}
replyprose(event) = ""
replyprose(event::ToolRequests) = hasvisual(event.content) ? String(event.content) : ""
jsonevent(event) = (; type=string(nameof(typeof(event))), content=eventtext(event), prose=replyprose(event))
jsonview(session) = (; session=string(session.id), events=JSONEvent[jsonevent(session.history[i]) for i in 1:length(session.history)])
function terminalview(session; draft="", status="", usage=nothing, account=nothing)
    session = visible(session)
    (; session=session.id, terminalhistory(session)..., streaming="", draft=String(draft),
       status=String(status), usage, account, report=terminalreport(session.history), lastreply=lastreply(session),
       labels=Dict{CardKey,String}(), expanded=Set{ActivityKey}(), clocks=Dict{GroupKey,ActivityClock}(),
       compaction=nothing, outbox=Pair{Symbol,String}[], pending=Symbol[])
end

@inline function finishprojection(snapshot, completed, idle, active="Running", fields=(streaming="",))
    pending = filter(!isequal(completed), snapshot.pending)
    merge(snapshot, (; pending, status=isempty(pending) ? idle : active), fields)
end

noticevalue(::Val{:started}, handle) = (; session=string(handle.session), run=string(handle.id))
noticevalue(::Val{:account}, account) = (; cost=cost(account))
noticevalue(::Val{:commit}, commit) = jsonview(visible(restore(commit)))
noticevalue(::Union{Val{:finished},Val{:snapshot}}, session) = jsonview(visible(session))
noticevalue(::Val{:delta}, delta) = (; kind=string(delta.kind), text=delta.text)
noticevalue(::Val, value) = string(value)
noticeview(notice) = (; session=string(notice.session), chat=string(notice.chat), run=string(notice.run), kind=string(notice.kind), value=noticevalue(Val(notice.kind), notice.value))
