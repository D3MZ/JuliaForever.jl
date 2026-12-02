using JuliaForever5, Test, Serialization
import Cordis

include("registry.jl")

include("scenarios.jl")

@testset "Full harness scenarios" begin
    observed = Scenarios.evidence()
    for check in observed.checks
        @testset "$(check.name)" begin
            @test check.passed
        end
    end
    @testset "Behavioral contract audit" begin
        @test allunique(contract.id for contract in observed.contracts)
        for contract in observed.contracts
            @testset "$(contract.name) [$(contract.status)]" begin
                @test contract.status == contract.expected
            end
        end
    end
end
flush(stdout)

include("providers.jl")
flush(stdout)
include("configuration.jl")
include("application.jl")
include("logging.jl")
include("summaries.jl")
include("contextperformance.jl")
flush(stdout)
include("storage.jl")
include("filetools.jl")
flush(stdout)
include("interfaces.jl")
include("terminal_display.jl")
include("terminal_usage.jl")
flush(stdout)
include("observers.jl")
include("web.jl")
include("webviews.jl")
flush(stdout)
include("swarm.jl")
flush(stdout)
include("host.jl")
