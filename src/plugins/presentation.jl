@nospecializeinfer eventtext(@nospecialize(event::Union{UserMessage,FinalResponse})) = string(getfield(event, :content))
eventtext(event::UserMessage{AttachedMessage}) = event.content.text
eventtext(event::ActionResult) = tooloutput(replyvalue(event.value))
eventtext(event::Failure) = event.message
eventtext(event::ToolRequests) = join((event.content, ("$(call.name)($(call.arguments))" for call in event.calls)...), "\n")
eventtext(event::ToolsCompleted) = join(("$(result.id) = $(result.value)" for result in event.results), "\n")
eventtext(event::Event) = sprint(show, event)

eventlabel(::UserMessage) = "You"
eventlabel(::FinalResponse) = "Assistant"
eventlabel(::ToolRequests) = "Tool requests"
eventlabel(::ToolsCompleted) = "Tool results"
eventlabel(event::Event) = string(nameof(typeof(event)))

eventparts(event::Event) = (eventlabel(event), eventtext(event))
eventparts(event::ActionResult) = (eventtext(event),)
eventlines(event) = (eventparts(event)..., "")
plainview(session) = join(Iterators.flatmap(eventlines, events(session)), "\n")
const JSONEvent = @NamedTuple{type::String,content::String,prose::String}
replyprose(event) = ""
replyprose(event::ToolRequests) = hasvisual(event.content) ? String(event.content) : ""
jsonevent(event) = (; type=string(nameof(typeof(event))), content=eventtext(event), prose=replyprose(event))
struct SessionEvents <: AbstractVector{JSONEvent}
    source::Session
end

Base.size(events::SessionEvents) = (length(events.source.history),)
Base.getindex(events::SessionEvents, index::Int) = jsonevent(events.source.history[index])
jsonview(session) = (; session=string(session.id), events=SessionEvents(session))

content(source::Session) = (; source, transcript(source)..., report=usagereport(events(source)), lastreply=lastreply(source))
activity() = (; labels=Dict{CardKey,String}(), expanded=Set{ActivityKey}(), clocks=Dict{GroupKey,ActivityClock}())

const StreamText = typeof(StringView(view(Memory{UInt8}(), 1:0)))
const EMPTY_STREAM = (; buffer=nothing, streaming="")

function conversationview(session; chat=session.id, draft="", status="", usage=nothing, account=nothing)
    (; session=session.id, chat, turns=Symbol[], run=nothing, content(visible(session))..., activity()...,
       EMPTY_STREAM..., draft=String(draft), status=String(status), usage, account,
       compaction=nothing, outbox=Pair{Symbol,String}[], pending=Symbol[], running=0)
end

const terminalview = conversationview

noticevalue(::Val{:started}, handle) = (; session=string(handle.session), run=string(handle.id))
noticevalue(::Val{:usage}, usage) = usage
noticevalue(::Val{:tool_label}, (index, call, label)) = (; index, id=string(call.id), label)
noticevalue(::Val{:account}, account) = (; cost=cost(account))
noticevalue(::Val{:commit}, commit) = jsonview(visible(restore(commit)))
noticevalue(::Union{Val{:finished},Val{:snapshot}}, session) = jsonview(visible(session))
noticevalue(::Val{:delta}, delta) = (; kind=string(delta.kind), text=delta.text)
noticevalue(::Val, value) = string(value)
noticeview(notice, kind=Val(notice.kind)) = (; session=string(notice.session), chat=string(notice.chat), run=string(notice.run), kind=string(notice.kind), value=noticevalue(kind, notice.value))
