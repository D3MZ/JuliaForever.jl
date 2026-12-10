import TOML

symbolkeys(value::AbstractDict) = (; (Symbol(key) => symbolkeys(entry) for (key, entry) in value)...)
symbolkeys(value::AbstractVector) = Tuple(symbolkeys.(value))
symbolkeys(value) = value
readconfig(path::AbstractString) = symbolkeys(TOML.parsefile(path))
configuration(request) = configuration(configuration(request.defaults, request.profile), request.overrides)
configuration(previous, proposed) = proposed
configuration(previous::NamedTuple, proposed::NamedTuple) = merge(previous, (; (name => configuration(get(previous, name, nothing), value) for (name, value) in pairs(proposed))...))

builtin!(:configuration, _ -> configuration; name="Configuration", description="Compose defaults, profiles, and overrides.", category="Core")
