using TOML

include(joinpath(@__DIR__, "..", "test", "scenarios.jl"))

observed = Scenarios.evidence()
all(check -> check.passed, observed.checks) || error("A composition scenario failed")
table(value) = Dict(string(key) => entry for (key, entry) in pairs(value))

results = Dict("schema" => 1, "source" => get(ENV, "GITHUB_SHA", "local"), "julia" => string(VERSION), "checks" => table.(observed.checks), "trace" => table.(observed.trace), "components" => table.(observed.components))
output = get(ARGS, 1, joinpath(@__DIR__, "..", "evidence", "results.toml"))
mkpath(dirname(output))
open(stream -> TOML.print(stream, results; sorted=true), output, "w")

for check in observed.checks
    println("PASS  $(check.name): $(check.detail)")
end
println("Recorded $(length(observed.trace)) events in $output")
