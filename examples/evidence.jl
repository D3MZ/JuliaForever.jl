using TOML, JuliaForever5

include(joinpath(@__DIR__, "..", "test", "scenarios.jl"))

observed = Scenarios.evidence()
@assert all(check -> check.passed, observed.checks)
table(value::NamedTuple) = Dict(string(key) => table(entry) for (key, entry) in pairs(value))
table(value::Tuple) = collect(table.(value))
table(value) = value

results = Dict("schema" => 1, "source" => get(ENV, "GITHUB_SHA", "local"), "julia" => string(VERSION), "threads" => Threads.nthreads(:default), "checks" => table.(observed.checks), "trace" => table.(observed.trace), "components" => table.(observed.components), "matrix" => table(observed.matrix))
output = get(ARGS, 1, joinpath(@__DIR__, "..", "evidence", "results.toml"))
mkpath(dirname(output))
open(stream -> TOML.print(stream, results; sorted=true), output, "w")
renderterminal(joinpath(dirname(output), "terminal.svg"), terminalview(observed.session; status="Complete"); width=120, height=36)

for check in observed.checks
    println("PASS  $(check.name): $(check.detail)")
end
println("Recorded $(length(observed.trace)) events in $output")
