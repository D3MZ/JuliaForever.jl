using FileWatching.Pidfile: trymkpidlock

abstract type Incident end
abstract type RepairAction end
struct ReportOnly <: RepairAction end
actionname(action::RepairAction) = string(nameof(typeof(action)))

struct RuntimeTrace <: Incident
    component::Symbol
    operation::Symbol
    trigger::Symbol
    duration::UInt64
    error::String
    stack::Vector{Tuple{String,Int}}
    session::Bool
end

signature(trace::RuntimeTrace) = (trace.component, trace.operation, trace.trigger)
incidentkey(trace::Incident) = join(signature(trace), '-')
incidenttitle(trace::Incident) = "JF " * join(signature(trace), ' ')
function incidentkey(trace::RuntimeTrace)
    site = isempty(trace.stack) ? nothing : first(trace.stack)
    key = join(signature(trace), '-')
    isempty(trace.error) ? key : key * '-' * bytes2hex(sha256(JSON.json((trace.error, site))))
end
sessiononly(trace::RuntimeTrace) = trace.session
tracedata(trace::RuntimeTrace) = (; trace.component, trace.operation, trace.trigger, duration_ns=trace.duration, trace.error, trace.stack)

packagepath() = normpath(joinpath(@__DIR__, "..", "..", ".."))

function sourcelocation(frame)
    info = frame.linfo
    info isa Core.MethodInstance && info.def isa Method && info.def.module === (@__MODULE__) || return nothing
    path = replace(relpath(abspath(String(frame.file)), packagepath()), '\\' => '/')
    startswith(path, "src/") ? (path, frame.line) : nothing
end

exceptionname(error) = parentmodule(typeof(error)) in (Base, Core, @__MODULE__) ? string(nameof(typeof(error))) : "ExternalException"

report!(::Nothing, component, operation, error, backtrace; session=false) = nothing
function report!(sink, component, operation, error, backtrace; session=false)
    error isa InterruptException && return nothing
    stack = Tuple{String,Int}[]
    for frame in stacktrace(backtrace)
        location = sourcelocation(frame)
        location === nothing || push!(stack, location)
        length(stack) >= repairoptions(sink).stack_frames && break
    end
    incident!(sink, RuntimeTrace(component, operation, :failure, 0, exceptionname(error), stack, session))
end

report!(sink, component, operation, duration::UInt64) = incident!(sink, RuntimeTrace(component, operation, :slow, duration, "", Tuple{String,Int}[], false))
report!(::Nothing, component, operation, duration::UInt64) = nothing

function tracejson(trace::Incident, revision)
    JSON.json((; schema=2, revision, julia=string(VERSION), os=string(Sys.KERNEL), arch=string(Sys.ARCH), tracedata(trace)...))
end

mitigation(::RuntimeTrace) = ReportOnly()
budget(::RuntimeTrace, settings) = settings.web_response_ms * 10^6

include("workspace.jl")
include("benchmark.jl")
include("harness.jl")
include("github.jl")

struct RepairService{P,R,S}
    publish::P
    revision::R
    settings::S
    directory::String
    jobs::Lockable{Dict{String,Channel{RepairAction}},ReentrantLock}
    serial::ReentrantLock
end

function RepairService(settings=DEFAULTS.performance; env=ENV, publish=publishrepair, revision=buildrevision,
                       directory=joinpath(get(env, "XDG_STATE_HOME", joinpath(homedir(), ".local", "state")), "jf", "repair"))
    counts = (settings.repair_attempts, settings.repair_turns, settings.benchmark_samples)
    all(n -> n isa Int && n > 0, counts) || throw(ArgumentError("Repair attempts, turns and benchmark samples must be positive integers."))
    min(settings.repair_seconds, settings.request_seconds, settings.web_response_ms, settings.sustained_frames, settings.trace_frames, settings.stack_frames, settings.diagnosis_bytes) > 0 ||
        throw(ArgumentError("Performance timeouts and diagnostic budgets must be positive."))
    RepairService(publish, revision, settings, directory, Lockable(Dict{String,Channel{RepairAction}}()), ReentrantLock())
end

struct RepairSink{S,A}
    service::S
    agent::A
end

const RUN_INCIDENTS = ScopedValues.ScopedValue{Union{Nothing,RepairSink}}(nothing)
repairoptions(sink) = DEFAULTS.performance
repairoptions(sink::RepairSink) = sink.service.settings

repairsink(model) = nothing
repairsink(host::Host) = repairsink(host, host.repair)
repairsink(host, ::Nothing) = nothing
repairsink(host, service::RepairService) = RepairSink(service, () -> hoststate(host).agent)

incident!(::Nothing, trace) = nothing
incident!(sink::Function, trace) = Channel{RepairAction}(1; spawn=true) do result
    action = Base.invokelatest(sink, trace)
    put!(result, action isa RepairAction ? action : ReportOnly())
end

function incident!(sink::RepairSink, trace::Incident)
    service = sink.service
    lock(service.jobs) do jobs
        get!(jobs, incidentkey(trace)) do
            Channel{RepairAction}(1; spawn=true) do answer
                put!(answer, mitigation(trace))
                lock(service.serial) do
                    Base.invokelatest(repair!, sink, trace)
                end
            end
        end
    end
end

function repair!(sink::RepairSink, trace)
    service = sink.service
    revision = service.revision()
    payload = tracejson(trace, revision)
    root = mkpath(service.directory; mode=0o700)
    directory = sessiononly(trace) ? mktempdir(root; cleanup=false) : mkpath(joinpath(root, something(revision, "unversioned"), incidentkey(trace)); mode=0o700)
    outcome = joinpath(directory, "outcome.json")
    job = trymkpidlock(joinpath(directory, "repair.pid"); stale_age=service.settings.repair_seconds)
    job === false && return
    try
        isfile(outcome) && return
        atomicwrite(io -> print(io, payload), joinpath(directory, "trace.json"))
        action = actionname(mitigation(trace))
        if sessiononly(trace) || revision === nothing
            save!(outcome, (; action, route=sessiononly(trace) ? :session : :local, attempts=0))
        else
            result = repair(sink.agent(), trace, payload, directory, service.settings)
            publication = if revision == service.revision()
                service.publish(trace, payload, revision, result, service.settings)
            else
                Publication(:stale, nothing)
            end
            save!(outcome, (; action, publication.route, publication.url, result.attempts, result.evidence))
        end
    catch error
        error isa InterruptException && rethrow()
        save!(joinpath(directory, "error.json"), (; error=sprint(showerror, error)))
    finally
        close(job)
    end
end

function advice(answer::Channel{RepairAction})
    isready(answer) ? fetch(answer) : isopen(answer) ? nothing : ReportOnly()
end
advice(::Nothing) = nothing
