isresponse(::Event) = false
isresponse(::Union{FinalResponse,ToolRequests}) = true
limits(request) = count(isresponse, request.history) < request.turns && sum(get(eventusage(event), :input, 0) + get(eventusage(event), :output, 0) for event in request.history; init=0) < request.tokens
