using Logging: @debug, @info, @warn

struct RunDiagnostic{T<:NamedTuple}
    fields::T
end

lognotice(notice::Notice) = @info "agent" session=notice.session run=notice.run event=notice.kind
lognotice(notice::Notice{<:RunDiagnostic}) = @debug "agent" session=notice.session run=notice.run event=notice.kind details=notice.value.fields

function rundiagnostic(logging, session, run, kind, fields=(;))
    Base.invokelatest(logging, Notice(session, run, kind, RunDiagnostic(fields)))
end

elapsedms(started) = (time_ns() - started) / 1e6
const TOOL_TRACE = Base.ScopedValues.ScopedValue{Union{Nothing,Function}}(nothing)
const RESPONSE_TRACE = Base.ScopedValues.ScopedValue{Union{Nothing,Function}}(nothing)

function failurefields(error, backtrace)
    frames = Iterators.take(Iterators.filter(frame -> !frame.from_c, stacktrace(backtrace)), 12)
    (; error_type=string(nameof(typeof(error))),
       stack=[(; fn=string(frame.func), file=basename(string(frame.file)), line=frame.line) for frame in frames])
end

struct RunLog
    path::String
    warned::Base.Lockable{Base.RefValue{Bool},ReentrantLock}
end

RunLog(path) = RunLog(abspath(path), Base.Lockable(Ref(false)))

logfields(::Notice) = (;)
logfields(notice::Notice{<:RunDiagnostic}) = notice.value.fields
logfields(notice::Notice{<:Commit}) = (; history_length=length(notice.value.previous.history) + length(notice.value.events),
    events=map(event -> string(nameof(typeof(event))), notice.value.events))

function (logging::RunLog)(notice::Notice)
    notice.kind in (:delta, :usage, :failed) && return nothing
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
                @warn "Could not write Julia Forever diagnostics" path=logging.path error_type=typeof(error)
            end
        end
    end
    nothing
end

disabledcallback(::Val{:logging}) = Returns(nothing)

builtin!(:logging, _ -> lognotice; name="Event logging", description="Record run, model, tool and terminal diagnostics.", category="Observability")
