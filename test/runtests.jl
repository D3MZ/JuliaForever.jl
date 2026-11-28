using JuliaForever5
using Test

@testset "JuliaForever5" begin
    @test greet() == "Hello, world!"
    @test greet("Julia") == "Hello, Julia!"
end
