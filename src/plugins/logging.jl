using Logging: @debug, @info

struct RunDiagnostic{T<:NamedTuple}
    fields::T
end

function lognotice(notice::Notice)
    @info "agent" session=notice.session run=notice.run event=notice.kind
    notice
end

function lognotice(notice::Notice{<:RunDiagnostic})
    @debug "agent" session=notice.session run=notice.run event=notice.kind details=notice.value.fields
    notice
end

function rundiagnostic(logging, session, run, kind, fields=(;))
    notice = Notice(session, run, kind, RunDiagnostic(fields))
    invokelatest(logging, notice)
    notice
end

elapsedms(started) = (time_ns() - started) / 1e6
const TOOL_TRACE = ScopedValues.ScopedValue{Union{Nothing,Function}}(nothing)
struct RunLog
    path::String
    lock::ReentrantLock
end

RunLog(path) = RunLog(abspath(path), ReentrantLock())

logfields(::Notice) = (;)
logfields(notice::Notice{<:RunDiagnostic}) = notice.value.fields
@nospecializeinfer function logfields(@nospecialize(notice::Notice{<:Commit}))
    commit = notice.value
    (; history_length=length(commit.previous.history) + length(commit.events),
       events=[string(nameof(typeof(event))) for event in commit.events])
end

function (logging::RunLog)(notice::Notice)
    if notice.kind ∉ (:delta, :usage, :failed)
        lock(logging.lock) do
            record = (; unix_time=time(), pid=getpid(), session=notice.session, run=notice.run, event=notice.kind, logfields(notice)...)
            line = JSON.json(record) * "\n"
            flags = Base.JL_O_WRONLY | Base.JL_O_CREAT | Base.JL_O_APPEND
            file = Base.Filesystem.open(logging.path, flags, 0o600)
            try
                write(file, line)
            finally
                close(file)
            end
        end
    end
    notice
end

logging(agent::Agent) = get(agent.plugins, :logging, nothing)
lognotice(::Nothing, notice) = nothing
lognotice(logger, notice) = logger(notice)
rundiagnostic(::Nothing, session, run, kind, fields=(;)) = nothing

component(::Type{RunLog}, options) = lognotice
componentname(::Type{RunLog}) = :logging
componentcategory(::Type{RunLog}) = "Observability"
componenttitle(::Type{RunLog}) = "Event logging"
