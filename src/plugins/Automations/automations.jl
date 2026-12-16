struct Schedule
    id::String
    name::String
    prompt::String
    source::String
    event::String
    next::Int
    every::Int
    missed::String
    enabled::Bool
end

struct Execution
    schedule::String
    name::String
    due::Int
    chat::String
    status::String
end

struct Calendar
    schedules::Vector{Schedule}
    history::Vector{Execution}
end
Calendar() = Calendar(Schedule[], Execution[])

mutable struct Automations
    lock::ReentrantLock
    timer::Union{Nothing,Timer}
    calendar::Calendar
    path::Union{Nothing,String}
end
component(::Type{Automations}, options) = Automations(ReentrantLock(), nothing, Calendar(), nothing)
componentcategory(::Type{Automations}) = "Tools"
dependencies(::Type{Automations}) = (:journal,)

@kwdef struct ScheduleAction <: Arguments
    action::String
    id::Union{Nothing,String} = nothing
    name::Union{Nothing,String} = nothing
    prompt::Union{Nothing,String} = nothing
    at::Union{Nothing,String} = nothing
    every_seconds::Union{Nothing,Int} = nothing
    event::Union{Nothing,String} = nothing
    missed::Union{Nothing,String} = nothing
end
componenttools(::Type{Automations}) = capabilities(
    Capability(:automations, :schedule, "List schedules and current UTC (list), inspect history, create, pause, resume, run now (run), or delete by id. Create with name, prompt and ISO UTC at (YYYY-MM-DDTHH:MM:SSZ), positive every_seconds, or event. Optional recurrence every_seconds with at. Missed: skip, latest or all. Event message.finished follows this chat; other names fire via /emit NAME. Each execution starts a new conversation while JF is open.", ScheduleAction),
)

const MISSED = ("skip", "latest", "all")
epoch() = floor(Int, time())
instant(seconds) = string(Dates.unix2datetime(seconds), 'Z')

function timerentry(host, config)
    start = context -> activate!(context, host, Cordis.resolve(context, :automations), config)
    Cordis.Entry(Symbol("#timer"), nothing, Cordis.Component(; dependencies=(:automations, :journal), effects=(start,)))
end

activate!(context, host, service, config) = (context, identity)
function activate!(context, host, service::Automations, config)
    config.interval_seconds > 0 && config.grace_seconds >= config.interval_seconds && config.missed in MISSED || throw(ArgumentError("Set a positive automation interval, grace >= interval and missed = skip, latest or all."))
    path = storage(Cordis.resolve(context, :journal), "automations.json")
    if service.timer === nothing || service.path != path
        service.path = path
        service.calendar = stored(path, Calendar)
        if any(run -> run.status == "running", service.calendar.history)
            transaction!(service) do calendar
                map!(calendar.history, calendar.history) do run
                    run.status == "running" ? Execution(run.schedule, run.name, run.due, run.chat, "interrupted") : run
                end
            end
        end
    end
    timer = Timer(0; interval=config.interval_seconds) do timer
        if !isopen(host.events)
            close(timer)
        elseif isopen(timer) && lock(() -> !isempty(service.calendar.schedules), service.lock)
            tick!(host, service)
        end
    end
    service.timer = timer
    (context, current -> (close(timer); current))
end

function transaction!(operation, service)
    lock(service.lock) do
        path = service.path
        if path === nothing
            operation(service.calendar)
        else
            mkpidlock(path * ".lock"; stale_age=DEFAULTS.automations.grace_seconds) do
                calendar = stored(path, Calendar)
                result = operation(calendar)
                save!(path, calendar)
                service.calendar = calendar
                result
            end
        end
    end
end

function schedule(action, source, missed, now)
    name, prompt = strip(something(action.name, "")), strip(something(action.prompt, ""))
    event, every = strip(something(action.event, "")), something(action.every_seconds, 0)
    at = action.at === nothing ? Dates.unix2datetime(now + every) : tryparse(Dates.DateTime, chopsuffix(action.at, "Z"))
    if isempty(name) || isempty(prompt)
        InvalidCommand("Provide a name and prompt.")
    elseif action.every_seconds !== nothing && every <= 0
        InvalidCommand("every_seconds must be positive.")
    elseif isempty(event) == (action.at === nothing && every == 0) || at === nothing
        InvalidCommand("Provide a UTC at and/or every_seconds, or one event name.")
    elseif missed ∉ MISSED
        InvalidCommand("Choose missed: $(join(MISSED, ", ")).")
    else
        Schedule(string(uuid4()), name, prompt, string(source), event, floor(Int, Dates.datetime2unix(at)), every, missed, true)
    end
end

reschedule(job; next=job.next, enabled=job.enabled) = Schedule(job.id, job.name, job.prompt, job.source, job.event, next, job.every, job.missed, enabled)
function claim!(calendar, index, now, grace)
    job = calendar.schedules[index]
    elapsed = now - job.next
    missed = elapsed > grace
    offset = missed && job.missed != "all" && job.every > 0 ? fld(elapsed, job.every) * job.every : 0
    due = job.next + offset
    calendar.schedules[index] = reschedule(job; next=due + job.every, enabled=job.every > 0)
    skip = job.missed == "skip" && now - due > grace
    if skip || (offset > 0 && job.missed == "skip")
        push!(calendar.history, Execution(job.id, job.name, job.next, "", "skipped"))
    end
    skip ? nothing : reserve!(calendar, job, due)
end

function reserve!(calendar, job, due)
    chat = "run-$(uuid4())"
    push!(calendar.history, Execution(job.id, job.name, due, chat, "running"))
    job => chat
end

function tick!(host, service, now=epoch())
    due(job) = job.enabled && isempty(job.event) && job.next <= now
    if lock(() -> any(due, service.calendar.schedules), service.lock)
        runs = transaction!(service) do calendar
            [claim!(calendar, i, now, settings(host).automations.grace_seconds) for (i, job) in enumerate(calendar.schedules) if due(job)]
        end
        foreach(run -> launch!(host, service, run), runs)
        changed!(host, host.state.value[].active)
    end
end

launch!(host, service, ::Nothing) = nothing
function launch!(host, service, (job, chat)::Pair)
    errormonitor(Threads.@spawn begin
        status = "failed"
        try
            id = Symbol(chat)
            lock(host.state) do value
                desk = value[].desk
                addsession!(value, id, Session(id), chatsettings(desk, job.source))
            end
            handle = submit(host, id, UserMessage(job.prompt))
            wait(handle.task; throw=false)
            status = string(runstate(handle))
        finally
            transaction!(service) do calendar
                index = findfirst(run -> run.chat == chat, calendar.history)
                item = calendar.history[index]
                calendar.history[index] = Execution(item.schedule, item.name, item.due, chat, status)
            end
            changed!(host, Symbol(chat))
        end
    end)
    (; conversation=chat)
end

function emit!(host, service, event, source=nothing)
    matches(job) = job.enabled && !isempty(event) && job.event == event && (source === nothing || job.source == string(source))
    if lock(() -> any(matches, service.calendar.schedules), service.lock)
        runs = transaction!(service) do calendar
            [reserve!(calendar, job, epoch()) for job in calendar.schedules if matches(job)]
        end
        foreach(run -> launch!(host, service, run), runs)
        length(runs)
    else
        0
    end
end

function trigger!(host, notice)
    if notice.kind === :finished && notice.chat !== notice.session && step(notice.value.history) isa FinalResponse
        service = get(pluginprofile(host.registry).plugins, :automations, nothing)
        service isa Automations && emit!(host, service, "message.finished", notice.chat)
    end
end

function manage!(host, service, source, action)
    config = settings(host).automations
    result = transaction!(service) do calendar
        if action.action == "create"
            job = schedule(action, source, something(action.missed, config.missed), epoch())
            job isa Schedule && push!(calendar.schedules, job)
            job
        else
            modify!(calendar, action.action, something(action.id, ""))
        end
    end
    status = result isa Pair ? launch!(host, service, result) : result
    changed!(host, source)
    status
end

function modify!(calendar, action, id)
    jobs = calendar.schedules
    index = findfirst(job -> job.id == id, jobs)
    if index === nothing
        InvalidCommand("Choose an existing schedule id.")
    elseif action == "delete"
        (; deleted=popat!(jobs, index).id)
    elseif action in ("resume", "pause")
        jobs[index] = reschedule(jobs[index]; enabled=action == "resume")
    elseif action == "run"
        reserve!(calendar, jobs[index], epoch())
    else
        InvalidCommand(commandsyntax(:schedules))
    end
end

scheduleview(job) = (; job.id, job.name, job.prompt, job.source, job.event, next=isempty(job.event) ? instant(job.next) : nothing, job.every, job.missed, job.enabled)
executionview(run) = (; run.schedule, run.name, due=instant(run.due), run.chat, run.status)
function agenda(service::Automations)
    lock(service.lock) do
        (; schedules=scheduleview.(service.calendar.schedules), history=executionview.(reverse(service.calendar.history)))
    end
end
agenda(service) = nothing

function (service::Automations)(request)
    (; host, chat) = CONVERSATION[]
    action = request.arguments
    if action.action in ("list", "history")
        list = agenda(service)
        action.action == "list" ? (; now=instant(epoch()), schedules=Tuple(list.schedules)) : (; history=Tuple(filter(run -> action.id === nothing || action.id == run.schedule, list.history)))
    else
        result = manage!(host, service, chat, action)
        result isa Schedule ? scheduleview(result) : result isa InvalidCommand ? (; error=result.message) : result
    end
end

function dispatchcommand(host, selected, ::Val{:schedules}, argument)
    service = get(pluginprofile(host.registry).plugins, :automations, nothing)
    parts = split(argument)
    if !(service isa Automations)
        InvalidCommand("Automations are disabled.")
    elseif isempty(parts)
        (; schedules, history) = agenda(service)
        jobs = map(schedules) do job
            repeat = iszero(job.every) ? "" : " · every $(job.every)s"
            trigger = job.next === nothing ? "on $(job.event)" : "$(job.next)$repeat · $(job.missed)"
            "$(job.name) · $(job.enabled ? "active" : "paused") · $trigger\n$(job.id)\n$(job.prompt)"
        end
        runs = ["$(run.due) · $(run.name) · $(run.status) · $(run.chat)" for run in history]
        join([commandsyntax(:schedules); jobs; runs], "\n\n")
    elseif length(parts) == 2 && first(parts) in ("run", "pause", "resume", "delete")
        result = manage!(host, service, target(hoststate(host), selected), ScheduleAction(action=first(parts), id=last(parts)))
        result isa InvalidCommand ? result : "Schedule updated."
    else
        InvalidCommand(commandsyntax(:schedules))
    end
end

function dispatchcommand(host, selected, ::Val{:emit}, name)
    service = get(pluginprofile(host.registry).plugins, :automations, nothing)
    service isa Automations && !isempty(strip(name)) && name != "message.finished" ? "Triggered $(emit!(host, service, strip(name))) runs." : InvalidCommand("Choose a custom event with automations enabled.")
end
