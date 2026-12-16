using Base.JuliaSyntax: @K_str, GreenNode, children, kind, parseall

decisions(node) = decisions(kind(node), children(node))
decisions(_, ::Nothing) = (0, 0, 0, 0)
function decisions(k, nodes)
    branches = k in (K"if", K"elseif", K"filter")
    ternary = k == K"?"
    conjunction = k in (K"&&", K".&&")
    disjunction = k in (K"||", K".||")
    counts = Int.((branches, ternary, conjunction, disjunction))
    for child in nodes
        counts = counts .+ decisions(child)
    end
    counts
end

# Read Git's cat-file --batch output without evaluating the source.
function report(input, output)
    while !eof(input)
        oid, _, size = split(readline(input))
        source = String(read(input, parse(Int, size)))
        read(input, UInt8)  # Separator after the blob.
        tree = parseall(GreenNode, source; filename=String(oid))
        println(output, oid, ' ', join(decisions(tree), ' '))
    end
end

report(stdin, stdout)
