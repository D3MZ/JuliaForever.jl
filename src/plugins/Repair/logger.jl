import Logging

# HTTP handles exceptions inside its connection tasks. Observe their original
# backtraces without changing either the response or the application's logger.
struct IncidentLogger{L,S} <: Logging.AbstractLogger
    parent::L
    sink::S
end

withincidents(f, ::Nothing) = f()
withincidents(f, sink) = Logging.with_logger(f, IncidentLogger(Logging.current_logger(), sink))
Logging.min_enabled_level(logger::IncidentLogger) = Logging.min_enabled_level(logger.parent)
Logging.shouldlog(logger::IncidentLogger, args...) = Logging.shouldlog(logger.parent, args...)
Logging.catch_exceptions(logger::IncidentLogger) = Logging.catch_exceptions(logger.parent)

function Logging.handle_message(logger::IncidentLogger, level, args...; kwargs...)
    Logging.handle_message(logger.parent, level, args...; kwargs...)
    exception = get(kwargs, :exception, nothing)
    if level >= Logging.Error && exception isa Tuple{Any,AbstractVector}
        fields = (; (key => kwargs[key] for key in (:method, :target, :peer) if haskey(kwargs, key))...)
        request = Base.structdiff(fields, NamedTuple{(:peer,)})
        record!(logger.sink, exception..., request) do io
            Logging.handle_message(Logging.ConsoleLogger(io; show_limited=false), level, args...; exception, fields..., unix_time=time(), pid=getpid())
        end
    end
end

# A server created by generated Julia belongs to its originating tool, not
# to the upstream repository. Give the model the exception behind the 500.
const LoggedFailure = ActionResult{<:Output{Object{ToolFailure}}}
replyvalue(value::Output{Object{ToolFailure}}) = value.preview
isaction(::LoggedFailure) = true
nextactions(::FinalResponse, ::LoggedFailure) = (Infer(),)

function record!(write, scope::ToolScope, error, backtrace, request)
    if !isready(scope.run.handle)
        failure = ToolFailure(diagnostic(error), string.(stacktrace(backtrace)))
        value = Output(scope.run.agent.objects, failure, resultbudget(scope.run.agent.settings))
        put!(scope.run, ActionResult(scope.parent, value))
    end
end
