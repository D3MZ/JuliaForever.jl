resultbudget(settings) = get(get(settings, :tool_results, (;)), :inline_bytes, nothing)

reference(id, value, bytes) = ToolReference(string(id), string(nameof(typeof(value))), resultmetadata(value, bytes))

Base.show(io::IO, reference::ToolReference) = print(io, tooloutput(reference))

resultmetadata(value, bytes) = (;)
resultmetadata(value::AbstractString, bytes) = (; bytes=ncodeunits(value))
resultmetadata(value::AbstractArray, bytes) = (; size=size(value))
resultmetadata(value::AbstractDict, bytes) = (; entries=length(value))
function resultmetadata(value::NamedTuple, bytes)
    error = get(value, :error, nothing)
    error isa AbstractString ? (; error=prefixbytes(error, bytes), exitcode=get(value, :exitcode, nothing)) : (; fields=length(value))
end

prefixbytes(value, bytes) = String(SubString(value, 1, prevind(value, thisind(value, min(ncodeunits(value), bytes) + 1))))

# A cheap lower bound keeps large and non-JSON values out of the serializer.
remaining(value, bytes) = -1
remaining(value::AbstractString, bytes) = bytes - ncodeunits(value)
remaining(value::Number, bytes) = isbits(value) ? bytes - 1 : -1
remaining(::Union{AbstractChar,Symbol,Nothing,Missing}, bytes) = bytes - 1
remaining(value::Pair, bytes) = remaining(value.second, remaining(value.first, bytes - 1))
function remaining(values::Union{Tuple,NamedTuple,AbstractArray,AbstractDict}, bytes)
    bytes -= length(values)
    for value in values
        bytes < 0 && break
        bytes = remaining(value, bytes)
    end
    bytes
end

contextvalue(value::ToolReference, id, bytes) = value
contextvalue(value, id, bytes) = remaining(value, bytes) >= 0 && ncodeunits(tooloutput(value)) <= bytes ? value : reference(id, value, bytes)

contextresult(event::Event, bytes) = event
contextresult(event::ToolsCompleted, bytes::Integer) = ToolsCompleted(map(result -> ToolResult(result.id, contextvalue(result.value, result.id, bytes)), event.results))

contextstep!(history::Vector{Event}, event::Event) = push!(history, event)
contextstep!(history::Vector{Event}, event::ContextChanged) = push!(empty!(history), UserMessage(event.content))

# The same chronological reduction as contextmap composition, with one local
# accumulator. History length must not become part of the compiled reducer.
Base.@nospecializeinfer function contexthistory(@nospecialize(history::Tuple), bytes=nothing)
    projected = Event[]
    sizehint!(projected, length(history))
    for index in 1:length(history)
        contextstep!(projected, history[index])
    end
    for index in eachindex(projected)
        projected[index] = contextresult(projected[index], bytes)
    end
    Tuple(projected)
end

Base.@nospecializeinfer function context(@nospecialize(request))
    instructions = join((request.system, (skill.content for skill in request.skills)...), "\n\n")
    bytes = any(tool -> tool.name === :julia, request.tools) ? get(request, :result_bytes, nothing) : nothing
    (; request.model, history=contexthistory(request.history, bytes), system=instructions, request.tools, request.headers, request.options)
end
