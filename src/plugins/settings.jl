import TOML

symbolkeys(value::AbstractDict) = (; (Symbol(key) => symbolkeys(entry) for (key, entry) in value)...)
symbolkeys(value::AbstractVector) = Tuple(symbolkeys.(value))
symbolkeys(value) = value
loadsettings(path::AbstractString) = symbolkeys(TOML.parsefile(path))

const DEFAULTS_PATH = joinpath(dirname(@__DIR__), "defaults.toml")
Base.include_dependency(DEFAULTS_PATH)
const DEFAULTS = loadsettings(DEFAULTS_PATH)

macro settings(name, section)
    group, fields... = section.args
    definitions = map(fields) do field
        value = :(DEFAULTS.$group.$field)
        :($field::typeof($value) = $value)
    end
    esc(:(@kwdef struct $name
        $(definitions...)
    end))
end

const PROVIDERS = (; (Symbol(protocol) => values for values in DEFAULTS.providers for protocol in values.protocols)...)
include("Accounts/catalog.jl")
providersettings(::Val{P}) where P = get(PROVIDERS, P) do
    haskey(ACCOUNTS, P) ? (; ACCOUNTS[P].endpoint, ACCOUNTS[P].environment) : (;)
end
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
    path
end

struct Settings <: Component end
implementation(::Settings) = mergesettings
