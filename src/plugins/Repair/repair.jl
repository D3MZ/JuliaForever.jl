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

signature(trace::RuntimeTrace) = (trace.component, trace.operation, trace.trigger)
incidentkey(trace::Incident) = join(signature(trace), '-')
incidenttitle(trace::Incident) = "JF " * join(signature(trace), ' ')
sessiononly(::RuntimeTrace) = false
tracedata(trace::RuntimeTrace) = (; trace.component, trace.operation, trace.trigger, duration_ns=trace.duration)

packagepath() = normpath(joinpath(@__DIR__, "..", "..", ".."))

report!(sink, component, operation, duration::UInt64) = incident!(sink, RuntimeTrace(component, operation, :slow, duration))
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
    RepairService(publish, revision, settings, directory, Lockable(Dict{String,Channel{RepairAction}}()), ReentrantLock())
end

struct RepairSink{S,A}
    service::S
    agent::A
end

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
    mkpidlock(joinpath(directory, "repair.pid"); stale_age=service.settings.repair_seconds) do
        if !isfile(outcome)
            atomicwrite(io -> print(io, payload), joinpath(directory, "trace.json"))
            result = diagnosis(sink, trace, payload, directory, revision)
            save!(outcome, (; action=actionname(mitigation(trace)), result...))
        end
    end
end

function diagnosis(sink, trace, payload, directory, revision)
    service = sink.service
    if sessiononly(trace) || isnothing(revision)
        (; route=sessiononly(trace) ? :session : :local, attempts=0)
    else
        result = repair(sink.agent(), trace, payload, directory, service.settings)
        publication = if revision == service.revision()
            service.publish(trace, payload, revision, result, service.settings)
        else
            Publication(:stale, nothing)
        end
        (; publication.route, publication.url, result.attempts, result.evidence)
    end
end

function advice(answer::Channel{RepairAction})
    isready(answer) ? fetch(answer) : isopen(answer) ? nothing : ReportOnly()
end
advice(::Nothing) = nothing
