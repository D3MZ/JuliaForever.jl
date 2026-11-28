module JuliaForever5

export greet

greet(name::AbstractString="world") = "Hello, $(name)!"

end
