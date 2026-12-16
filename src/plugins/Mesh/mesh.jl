struct LocalCompute end

struct Mesh{N}
    node::N
end

component(::Type{Mesh}, context) = Mesh(Cordis.resolve(context, :journal).node)
dependencies(::Type{Mesh}) = (:journal,)
componentdefault(::Type{Mesh}) = false
componenttitle(::Type{Mesh}) = "Compute and memory"
componentcategory(::Type{Mesh}) = "Core"

struct MeshAction{A} <: Arguments
    operation::Symbol
    arguments::A
end

function schema(::Type{MeshAction})
    text = schema(Union{Nothing,String})
    names = schema(Union{Nothing,Vector{String}})
    integer = schema(Union{Nothing,Int})
    operation = (type="string", enum=("status", "route", "submit", "result", "retry", "cancel", "read", "write", "delete", "resolve", "repair", "discover", "probe", "bootstrap"))
    properties = (; operation, id=text, key=text, value=text, parents=names, namespace=text, version=text,
        kind=text, payload=text, requirements=text, target=text, replayable=schema(Union{Nothing,Bool}),
        host=text, system=text, executable=text, project=text, config=text, install=names, endpoint=text, configuration=text,
        restart_seconds=integer, restart_attempts=integer)
    (; type="object", properties, required=["operation"], additionalProperties=false)
end

function Base.parse(::Type{MeshAction}, values::NamedTuple)
    arguments = (; (name => meshfield(Val(name), value) for (name, value) in pairs(values) if name !== :operation && value !== nothing)...)
    MeshAction(Symbol(values.operation), arguments)
end

meshfield(field, value) = value
meshfield(::Union{Val{:requirements},Val{:payload}}, value::String) = symbolkeys(JSON.parse(value))

componenttools(::Type{Mesh}) = capabilities(
    Capability(:mesh, :mesh, "Inspect peers, route or submit work, retrieve results by id, and read/write causal memory by key. Resolve conflicts with explicit parents. requirements and payload are JSON object strings. Submit kind process (argv), tool (role, operation, arguments), or agent (prompt); target is a peer id or auto. replayable permits duplicates after partitions: use only for pure or idempotent work. Probe or bootstrap authorized SSH hosts with native Julia executable, project and config paths; system is posix, linux, macos or windows. Bootstrap takes a TOML configuration string and endpoint.", MeshAction; operation=:dispatch),
)

computer(agent) = computer(get(agent.plugins, :mesh, LocalCompute()))
computer(compute::LocalCompute) = compute
computer(mesh::Mesh) = mesh

meshagent!(registry, agent, root, directory) = invokelatest(assemble!, registry, agent, root, directory, Val(agent.settings.mesh.enabled))
assemble!(registry, agent, root, directory, ::Val{false}) = agent

compute(::LocalCompute, run, session, invocation, id) = performlocal(run, session, invocation, id)
inference(::LocalCompute, run, session) = inferlocal(run, session)
childdriver(::LocalCompute, agent) = drive

appcommand(::Val{:mesh}, arguments::Tuple{AbstractString}) = meshdaemon(only(arguments))

include("Fabric/fabric.jl")
include("codec.jl")
include("journal.jl")
include("peer.jl")
