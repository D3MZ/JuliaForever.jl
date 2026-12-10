import TOML

symbolkeys(value::AbstractDict) = (; (Symbol(key) => symbolkeys(entry) for (key, entry) in value)...)
symbolkeys(value::AbstractVector) = Tuple(symbolkeys.(value))
symbolkeys(value) = value
loadsettings(path::AbstractString) = symbolkeys(TOML.parsefile(path))

const DEFAULTS_PATH = joinpath(dirname(@__DIR__), "defaults.toml")
Base.include_dependency(DEFAULTS_PATH)
const DEFAULTS = loadsettings(DEFAULTS_PATH)

const PROVIDERS = (; (Symbol(protocol) => values for values in DEFAULTS.providers for protocol in values.protocols)...)
providersettings(::Val{P}) where P = get(PROVIDERS, P, (;))
defaultendpoint(protocol) = get(providersettings(protocol), :endpoint, "")
credentialname(protocol) = get(providersettings(protocol), :environment, "")
mergesettings(request) = mergesettings(mergesettings(request.defaults, request.profile), request.overrides)
mergesettings(previous, proposed) = proposed
mergesettings(previous::NamedTuple, proposed::NamedTuple) = merge(previous, (; (name => mergesettings(get(previous, name, nothing), value) for (name, value) in pairs(proposed))...))

function atomicwrite(writecontents, path)
    mkpath(dirname(abspath(path)); mode=0o700)
    mktemp(dirname(abspath(path))) do temporary, io
        writecontents(io)
        close(io)
        Base.Filesystem.rename(temporary, path)
    end
end

builtin!(:settings, _ -> mergesettings; name="Settings", description="Merge settings from defaults, profiles, and overrides.", category="Core")
