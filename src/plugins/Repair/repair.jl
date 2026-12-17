abstract type Incident end
abstract type RepairAction end
struct ReportOnly <: RepairAction end
actionname(action::RepairAction) = string(nameof(typeof(action)))

struct RuntimeTrace <: Incident
    component::Symbol
    operation::Symbol
    trigger::Symbol
    duration::UInt64
end

struct FailureTrace{R} <: Incident
    exception::Symbol
    stack::Vector{String}
    detail::String
    request::R
    log::String
end

signature(trace::RuntimeTrace) = (trace.component, trace.operation, trace.trigger)
site(trace) = (:runtime, trace.exception, first(trace.stack))
signature(trace::FailureTrace) = site(trace)
incidentkey(trace::Incident) = incidentkey(signature(trace))
incidentkey(parts::Tuple) = join(parts, '-')
incidentid(revision, trace) = digest((revision, incidentkey(trace)))
incidenttitle(trace::Incident) = "JF " * join(signature(trace), ' ')
sessiononly(::Incident) = false
tracedata(trace::RuntimeTrace) = (; trace.component, trace.operation, trace.trigger, duration_ns=trace.duration)
tracedata(trace::FailureTrace) = (; component=:runtime, trigger=:failure, trace.exception, trace.stack, trace.detail, trace.request, trace.log)

packagepath() = normpath(joinpath(@__DIR__, "..", "..", ".."))
report!(sink, component, operation, duration::UInt64) = incident!(sink, RuntimeTrace(component, operation, :slow, duration))
report!(::Nothing, component, operation, duration::UInt64) = nothing
mitigation(::Incident) = ReportOnly()
budget(::RuntimeTrace, settings) = settings.web_response_ms * 10^6
budget(::FailureTrace, settings) = nothing

struct RepairService{R,S,L}
    revision::R
    settings::S
    launch::L
    directory::String
    jobs::Lockable{Dict{String,Channel{RepairAction}},ReentrantLock}
end

statehome(env) = get(env, "XDG_STATE_HOME", joinpath(homedir(), ".local", "state"))

function RepairService(settings=DEFAULTS.performance; env=ENV, revision=buildrevision, launch=identity,
                       directory=joinpath(statehome(env), "jf", "repair"))
    RepairService(revision, settings, launch, joinpath(directory, "queue", split(settings.repository, '/')...), Lockable(Dict{String,Channel{RepairAction}}()))
end

struct RepairSink{S}
    service::S
end

repairoptions(sink) = DEFAULTS.performance
repairoptions(sink::RepairSink) = sink.service.settings
repairsink(model) = nothing
repairsink(callback::Fix1) = repairsink(callback.x)
repairsink(host::Host) = repairsink(host, host.repair)
repairsink(host, ::Nothing) = nothing
repairsink(host, service::RepairService) = RepairSink(service)

incident!(::Nothing, trace) = nothing
incident!(sink::Function, trace) = Channel{RepairAction}(1; spawn=true) do result
    action = Base.invokelatest(sink, trace)
    put!(result, action isa RepairAction ? action : ReportOnly())
end

function incident!(sink::RepairSink, trace::Incident; key=incidentkey(trace), revision=sink.service.revision)
    service = sink.service
    lock(service.jobs) do jobs
        get!(jobs, key) do
            Channel{RepairAction}(1; spawn=true) do answer
                action = mitigation(trace)
                if !sessiononly(trace)
                    version = revision()
                    data = (; revision=version, julia=string(VERSION), os=string(Sys.KERNEL), arch=string(Sys.ARCH),
                        title=incidenttitle(trace), action=actionname(action), limit_ns=budget(trace, service.settings), tracedata(trace)...)
                    enqueue!(service, incidentid(version, trace), data)
                    service.launch(service)
                end
                put!(answer, action)
            end
        end
    end
end

function advice(answer::Channel{RepairAction})
    isready(answer) ? fetch(answer) : isopen(answer) ? nothing : ReportOnly()
end
advice(::Nothing) = nothing

# Observe completed tasks without changing what the original caller sees from fetch.
monitor!(::Nothing, task) = nothing
function monitor!(sink::RepairSink, task)
    errormonitor(Threads.@spawn begin
        wait(task; throw=false)
        istaskfailed(task) && record!(sink, task)
    end)
end

record!(sink::RepairSink, task::Task) = record!(sink, last(current_exceptions(task))...)
cause(error, backtrace) = error, backtrace
cause(error::TaskFailedException, backtrace) = cause(last(current_exceptions(error.task))...)

function record!(sink::RepairSink, error, backtrace)
    record!(sink, error, backtrace, (;)) do io
        showerror(io, error, backtrace)
    end
end

function record!(write, sink::RepairSink, error, backtrace, request)
    exception, origin = cause(error, backtrace)
    frames = [string(basename(string(frame.file)), ':', frame.line) for frame in stacktrace(origin) if frame.line > 0 && parentmodule(frame) === @__MODULE__]
    if !isempty(frames)
        detail = prefixbytes(diagnostic(exception), repairoptions(sink).diagnosis_bytes)
        trace = FailureTrace(nameof(typeof(exception)), frames, detail, request, joinpath("traces", "$(uuid4()).log"))
        revision = sink.service.revision()
        id = incidentid(revision, trace)
        # Archive every occurrence before coalescing work by revision, exception and source site.
        atomicwrite(write, joinpath(sink.service.directory, id, trace.log))
        fetch(incident!(sink, trace; key=id, revision=Returns(revision)))
    end
end

include("logger.jl")
include("workspace.jl")
include("revision.jl")
include("observe.jl")
include("queue.jl")
include("benchmark.jl")
include("progress.jl")
include("harness.jl")
include("github.jl")
