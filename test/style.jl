using Test

function hasdocstring(node)
    syntax = Base.JuliaSyntax
    string(syntax.kind(node)) == "doc" || any(hasdocstring, something(syntax.children(node), ()))
end

@testset "Julia source contracts" begin
    syntax = Base.JuliaSyntax
    source = joinpath(pkgdir(JuliaForever5), "src")
    for (directory, _, names) in walkdir(source), name in names
        if endswith(name, ".jl")
            path = joinpath(directory, name)
            text = read(path, String)
            tokens = syntax.tokenize(text)
            @test !any(token -> string(syntax.kind(token)) == "Comment", tokens)
            @test !any(token -> string(syntax.kind(token)) == "return", tokens)
            @test !hasdocstring(syntax.parseall(syntax.SyntaxNode, text))
        end
    end
end
