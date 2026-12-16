module Fabric

import HTTP, JSON, SHA, TOML
using UUIDs: uuid4
using Random: RandomDevice

using FileWatching.Pidfile: mkpidlock

include("memory.jl")
include("routing.jl")
include("discovery.jl")
include("service.jl")
include("progress.jl")
include("runtime.jl")

end
