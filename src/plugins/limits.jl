isresponse(::Event) = false
isresponse(::Union{FinalResponse,ToolRequests}) = true
Base.@nospecializeinfer function limits(@nospecialize(request))
    turns = tokens = 0
    history = getfield(request, :history)
    for i in 1:length(history)
        event = history[i]
        turns += isresponse(event)
        value = eventusage(event)
        tokens += get(value, :input, 0) + get(value, :output, 0)
    end
    turns < getfield(request, :turns) && tokens < getfield(request, :tokens)
end

builtin!(:limits, _ -> limits; name="Execution limits", description="Enforce configured turn and token limits.", category="Core")
