meshvalue(value; assets=nothing) = meshencode(value, assets)
meshvalue(::Val{:decode}, payload; assets=nothing) = meshdecode(payload, assets)

meshencode(value, assets) = throw(ArgumentError("Unsupported mesh value type $(typeof(value)). Define an explicit portable codec."))
meshencode(::Nothing, assets) = nothing
meshencode(value::Bool, assets) = value
meshencode(value::AbstractString, assets) = String(value)
meshencode(value::Symbol, assets) = Dict("type" => "Symbol", "value" => string(value))
meshencode(value::UUID, assets) = Dict("type" => "UUID", "value" => string(value))
meshencode(value::Char, assets) = Dict("type" => "Char", "value" => string(value))
meshencode(::Missing, assets) = Dict("type" => "Missing")
meshencode(value::Union{Int8,Int16,Int32,Int64,Int128,UInt8,UInt16,UInt32,UInt64,UInt128,Float16,Float32,Float64,BigInt}, assets) = Dict("type" => "Number", "kind" => string(nameof(typeof(value))), "value" => string(value))
meshencode(value::BigFloat, assets) = Dict("type" => "BigFloat", "precision" => precision(value), "value" => string(value))
meshencode(value::Rational, assets) = Dict("type" => "Rational", "numerator" => meshencode(numerator(value), assets), "denominator" => meshencode(denominator(value), assets))
meshencode(value::Complex, assets) = Dict("type" => "Complex", "real" => meshencode(real(value), assets), "imag" => meshencode(imag(value), assets))
meshencode(value::Tuple, assets) = Dict("type" => "Tuple", "values" => [meshencode(entry, assets) for entry in value])
meshencode(value::Vector{UInt8}, assets) = Dict("type" => "Bytes", "value" => base64encode(value))
meshencode(value::AbstractVector, assets) = Dict("type" => "Vector", "values" => [meshencode(entry, assets) for entry in value])
meshencode(value::Pair, assets) = Dict("type" => "Pair", "first" => meshencode(first(value), assets), "second" => meshencode(last(value), assets))
meshencode(value::Arguments, assets) = meshencode((; pairs(value)...), assets)
meshencode(value::NamedTuple, assets) = Dict("type" => "NamedTuple", "keys" => string.(collect(keys(value))), "values" => [meshencode(entry, assets) for entry in values(value)])
function meshencode(value::AbstractDict, assets)
    entries = sort!(collect(pairs(value)); by=entry -> Fabric.canonical(meshencode(first(entry), assets)))
    Dict("type" => "Dict", "entries" => [meshencode(entry, assets) for entry in entries])
end

meshdecode(value, assets) = throw(ArgumentError("Unsupported mesh payload $(typeof(value))."))
meshdecode(value::Union{Nothing,Bool,AbstractString}, assets) = value
meshdecode(payload::AbstractDict, assets) = meshdecode(Val(Symbol(payload["type"])), payload, assets)
meshdecode(::Val{:Symbol}, payload, assets) = Symbol(payload["value"])
meshdecode(::Val{:UUID}, payload, assets) = UUID(payload["value"])
meshdecode(::Val{:Char}, payload, assets) = only(payload["value"])
meshdecode(::Val{:Missing}, payload, assets) = missing
meshdecode(::Val{:Number}, payload, assets) = parse(meshnumber(Val(Symbol(payload["kind"]))), payload["value"])
meshdecode(::Val{:BigFloat}, payload, assets) = BigFloat(payload["value"], RoundNearest; precision=payload["precision"])
meshdecode(::Val{:Rational}, payload, assets) = meshdecode(payload["numerator"], assets) // meshdecode(payload["denominator"], assets)
meshdecode(::Val{:Complex}, payload, assets) = complex(meshdecode(payload["real"], assets), meshdecode(payload["imag"], assets))
meshdecode(::Val{:Tuple}, payload, assets) = Tuple(meshdecode(entry, assets) for entry in payload["values"])
meshdecode(::Val{:Bytes}, payload, assets) = base64decode(payload["value"])
meshdecode(::Val{:Vector}, payload, assets) = [meshdecode(entry, assets) for entry in payload["values"]]
meshdecode(::Val{:Pair}, payload, assets) = meshdecode(payload["first"], assets) => meshdecode(payload["second"], assets)
function meshdecode(::Val{:NamedTuple}, payload, assets)
    names = Tuple(Symbol.(payload["keys"]))
    NamedTuple{names}(Tuple(meshdecode(entry, assets) for entry in payload["values"]))
end
meshdecode(::Val{:Dict}, payload, assets) = Dict(meshdecode(entry, assets) for entry in payload["entries"])

meshnumber(type) = throw(ArgumentError("Unsupported mesh numeric type $type."))
meshnumber(::Val{:Int8}) = Int8
meshnumber(::Val{:Int16}) = Int16
meshnumber(::Val{:Int32}) = Int32
meshnumber(::Val{:Int64}) = Int64
meshnumber(::Val{:Int128}) = Int128
meshnumber(::Val{:UInt8}) = UInt8
meshnumber(::Val{:UInt16}) = UInt16
meshnumber(::Val{:UInt32}) = UInt32
meshnumber(::Val{:UInt64}) = UInt64
meshnumber(::Val{:UInt128}) = UInt128
meshnumber(::Val{:Float16}) = Float16
meshnumber(::Val{:Float32}) = Float32
meshnumber(::Val{:Float64}) = Float64
meshnumber(::Val{:BigInt}) = BigInt

function meshrecord(value, assets)
    fields = Dict(string(name) => meshencode(getfield(value, name), assets) for name in fieldnames(typeof(value)))
    Dict("schema" => 1, "type" => string(nameof(typeof(value))), "fields" => fields)
end

meshencode(value::Union{ToolCall,ToolResult,ToolFailure,RunResult,ToolExecution,AttachedMessage,TextPage,ImagePage,ShellImage,Commit,CostCheckpoint}, assets) = meshrecord(value, assets)

function meshencode(output::Output, source)
    value = read(source.objects, output)
    preview = meshpreview(output.preview, value, source)
    Dict("type" => "Output", "value" => meshencode(value, source), "preview" => preview)
end

meshpreview(::Object, value, source) = Dict("type" => "reference")
meshpreview(page::FilePage, value, source) = Dict("type" => "page", "count" => length(page.items))
meshpreview(preview, value, source) = preview === value ? Dict("type" => "inline") : Dict("type" => "custom", "value" => meshencode(preview, source))

function meshdecode(::Val{:Output}, payload, destination)
    value = meshdecode(payload["value"], destination)
    object = write(destination.objects, value)
    preview = payload["preview"]
    Output(object, meshpreview(Val(Symbol(preview["type"])), preview, value, object, destination))
end

meshpreview(::Val{:reference}, preview, value, object, destination) = object
meshpreview(::Val{:inline}, preview, value, object, destination) = value
meshpreview(::Val{:page}, preview, value, object, destination) = FilePage(value[1:preview["count"]], length(value), string(object))
meshpreview(::Val{:custom}, preview, value, object, destination) = meshdecode(preview["value"], destination)

meshencode(value::Event, assets) = meshevent(value; assets)
meshencode(value::Session, assets) = meshsession(value; assets)

meshconstructor(type) = throw(ArgumentError("Unsupported mesh record type $type."))
meshconstructor(::Val{:UserMessage}) = UserMessage
meshconstructor(::Val{:FinalResponse}) = FinalResponse
meshconstructor(::Val{:ToolRequests}) = ToolRequests
meshconstructor(::Val{:ToolsCompleted}) = ToolsCompleted
meshconstructor(::Val{:ActionResult}) = ActionResult
meshconstructor(::Val{:RunFailure}) = RunFailure
meshconstructor(::Val{:ChatGPTFailure}) = ChatGPTFailure
meshconstructor(::Val{:ContextSelection}) = ContextSelection
meshconstructor(::Val{:Compact}) = Compact
meshconstructor(::Val{:MessageRef}) = MessageRef
meshconstructor(::Val{:ToolCall}) = ToolCall
meshconstructor(::Val{:ToolResult}) = ToolResult
meshconstructor(::Val{:ToolFailure}) = ToolFailure
meshconstructor(::Val{:RunResult}) = RunResult
meshconstructor(::Val{:ToolExecution}) = ToolExecution
meshconstructor(::Val{:AttachedMessage}) = AttachedMessage
meshconstructor(::Val{:TextPage}) = TextPage
meshconstructor(::Val{:ImagePage}) = ImagePage
meshconstructor(::Val{:ShellImage}) = ShellImage
meshconstructor(::Val{:Commit}) = Commit
meshconstructor(::Val{:CostCheckpoint}) = CostCheckpoint
meshconstructor(::Val{:Session}) = Session

function meshdecode(type::Val, payload, assets)
    payload["schema"] isa Integer && !(payload["schema"] isa Bool) && payload["schema"] == 1 || throw(ArgumentError("Unsupported mesh record schema."))
    constructor = meshconstructor(type)
    names = fieldnames(constructor)
    Set(keys(payload["fields"])) == Set(string.(names)) || throw(ArgumentError("Invalid mesh record fields."))
    constructor((meshdecode(payload["fields"][string(name)], assets) for name in names)...)
end

meshevent(event::Event; assets=nothing) = throw(ArgumentError("Unsupported mesh event type $(typeof(event)). Define an explicit portable codec."))
meshevent(event::Union{UserMessage,FinalResponse,ToolRequests,ToolsCompleted,ActionResult,RunFailure,ChatGPTFailure,ContextSelection,Compact,MessageRef}; assets=nothing) = meshrecord(event, assets)
function meshevent(payload::AbstractDict; assets=nothing)
    event = meshdecode(payload, assets)
    event isa Event || throw(ArgumentError("Expected a mesh event."))
    event
end

meshsession(session::Session; assets=nothing) = meshrecord(session, assets)
function meshsession(payload::AbstractDict; assets=nothing)
    session = meshdecode(payload, assets)
    session isa Session || throw(ArgumentError("Expected a mesh session."))
    session
end

meshassets(::Nothing) = throw(ArgumentError("An Assets store is required to transfer mesh attachments and retained logs."))
meshassets(assets::Assets) = assets

function meshencode(asset::Asset, assets)
    bytes = read(meshassets(assets), asset)
    Dict("type" => "Asset", "id" => string(asset.id), "name" => asset.name, "mime" => asset.mime,
        "digest" => bytes2hex(sha256(bytes)), "bytes" => base64encode(bytes))
end

function meshbytes(payload)
    bytes = base64decode(payload["bytes"])
    bytes2hex(sha256(bytes)) == payload["digest"] || throw(ArgumentError("Mesh artifact digest mismatch."))
    bytes
end

function meshdecode(::Val{:Asset}, payload, assets)
    destination = meshassets(assets)
    asset = Asset(UUID(payload["id"]), payload["name"], payload["mime"])
    bytes = meshbytes(payload)
    path = pathofasset(destination, asset)
    isfile(path) && read(path) != bytes && throw(ArgumentError("Conflicting mesh asset UUID $(asset.id)."))
    atomicwrite(io -> write(io, bytes), path)
    asset
end

meshlog(::Nothing) = nothing
function meshlog(path::AbstractString)
    bytes = read(path)
    Dict("name" => basename(path), "digest" => bytes2hex(sha256(bytes)), "bytes" => base64encode(bytes))
end

function meshencode(output::ShellOutput, assets)
    Dict("type" => "ShellOutput", "text" => output.text, "path" => output.path,
        "exitcode" => output.exitcode, "signal" => output.signal, "log" => meshlog(output.path))
end

meshlog(::Nothing, assets) = nothing
function meshlog(payload::AbstractDict, assets)
    destination = meshassets(assets)
    bytes = meshbytes(payload)
    path = joinpath(destination.directory, "mesh-" * bytes2hex(sha256(bytes)))
    atomicwrite(io -> write(io, bytes), path)
    path
end

meshlogtext(text, ::Nothing, ::Nothing) = text
meshlogtext(text, source::String, destination::String) = replace(text, source => destination)
function meshdecode(::Val{:ShellOutput}, payload, assets)
    path = meshlog(payload["log"], assets)
    ShellOutput(meshlogtext(payload["text"], payload["path"], path), path, payload["exitcode"], payload["signal"])
end
