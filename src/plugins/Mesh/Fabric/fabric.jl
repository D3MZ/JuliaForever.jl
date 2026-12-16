module Fabric

import HTTP, JSON, SHA, TOML
using UUIDs: uuid4
using Random: RandomDevice

isschema(value, version) = false
isschema(value::Integer, version) = value == version
isschema(::Bool, version) = false

include("memory.jl")
include("lease.jl")
include("routing.jl")
include("discovery.jl")
include("service.jl")
include("progress.jl")
include("runtime.jl")

end
