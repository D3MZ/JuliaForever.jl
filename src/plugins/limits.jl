tally(turns, tokens, ::Event) = turns, tokens
function tally(turns, tokens, event::Union{FinalResponse,ToolRequests})
    usage = event.usage
    turns + 1, tokens + (get(usage, :input, 0) + get(usage, :output, 0))
end

Base.@nospecializeinfer function limits(@nospecialize(request))
    turns, tokens = getfield(request, :turns), getfield(request, :tokens)
    (turns == Inf && tokens == Inf) || withinlimits(getfield(request, :history), turns, tokens)
end

indexer(::Tuple) = getfield
indexer(history) = getindex

Base.@nospecializeinfer function withinlimits(@nospecialize(history), turnlimit, tokenlimit)
    at = indexer(history)
    turns = tokens = 0
    for index in 1:length(history)
        turns, tokens = tally(turns, tokens, at(history, index))
    end
    turns < turnlimit && tokens < tokenlimit
end

builtin!(:limits, _ -> limits; name="Execution limits", description="Enforce configured turn and token limits.", category="Core")
