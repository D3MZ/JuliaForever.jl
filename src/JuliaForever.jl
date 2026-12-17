module JuliaForever

include("Cordis.jl")
include("plugins/load.jl")
include("precompile.jl")

function __init__()
    # Julia serialization keys existing journal objects by both package UUID and name.
    legacy = Base.PkgId(Base.PkgId(@__MODULE__).uuid, "JuliaForever5")
    lock(Base.require_lock) do
        get!(Base.loaded_modules, legacy, @__MODULE__)
    end
    nothing
end

end
