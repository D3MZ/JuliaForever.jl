using Logging: @debug, @info, @warn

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
const RESPONSE_TRACE = ScopedValues.ScopedValue{Union{Nothing,Function}}(nothing)

function failurefields(error, backtrace)
    frames = Iterators.take(Iterators.filter(frame -> !frame.from_c, stacktrace(backtrace)), 12)
    (; error_type=string(nameof(typeof(error))),
       stack=[(; fn=string(frame.func), file=basename(string(frame.file)), line=frame.line) for frame in frames])
end

struct RunLog
    path::String
    warned::Lockable{RefValue{Bool},ReentrantLock}
end

RunLog(path) = RunLog(abspath(path), Lockable(Ref(false)))

logfields(::Notice) = (;)
logfields(notice::Notice{<:RunDiagnostic}) = notice.value.fields
@nospecializeinfer function logfields(@nospecialize(notice::Notice{<:Commit}))
    commit = notice.value
    (; history_length=length(commit.previous.history) + length(commit.events),
       events=[string(nameof(typeof(event))) for event in commit.events])
end

function (logging::RunLog)(notice::Notice)
    if notice.kind ∉ (:delta, :usage, :failed)
        lock(logging.warned) do warned
            try
                record = (; unix_time=time(), pid=getpid(), session=notice.session, run=notice.run, event=notice.kind, logfields(notice)...)
                line = JSON.json(record) * "\n"
                flags = Base.JL_O_WRONLY | Base.JL_O_CREAT | Base.JL_O_APPEND
                file = Base.Filesystem.open(logging.path, flags, 0o600)
                try
                    write(file, line)
                finally
                    close(file)
                end
            catch error
                error isa InterruptException && rethrow()
                if !warned[]
                    warned[] = true
                    @warn "Could not write diagnostics" path=logging.path error_type=typeof(error)
                end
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
