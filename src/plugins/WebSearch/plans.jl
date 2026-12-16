function isavailable(::WebSearch, settings)
    (; protocol, endpoint) = settings.model
    haskey(ACCOUNT_SETTINGS.search, protocol) && protocol == settings.authentication.protocol && rstrip(endpoint, '/') == defaultendpoint(Val(protocol))
end

function (::WebSearch)(request::ToolRequest{WebQuery})
    (; plugins, settings) = request.run.agent
    plan = ACCOUNT_SETTINGS.search[settings.model.protocol]
    headers = plugins.authentication(settings.authentication)
    search(Val(Symbol(plan.api)), plan, headers, request.arguments.query, settings)
end

search(::Val{:index}, plan, headers, query, settings) = search(plan, headers, query, settings.responses)

function search(::Val{:qwen}, plan, headers, query, settings)
    url = requesturl(Responses(), settings.model)
    body = JSON.json((; settings.web_search.qwen..., input=query, tools=(settings.web_search.responses,), stream=true, store=false))
    response = responseitems(url, streamheaders(headers...), body, settings.responses, identity)
    sources = (source for item in response.output if item.type == "web_search_call" for source in get(item.action, :sources, ()))
    cite(responseevent(Responses(), response).content, sources)
end

function eventdata(event)
    lines = (chopprefix(line, "data:") for line in eachline(IOBuffer(event)) if startswith(line, "data:"))
    jsoninput(join(lines, '\n'))
end

function searchreply(response)
    body = String(response.body)
    if startswith(HTTP.header(response, "Content-Type"), "text/event-stream")
        messages = (eventdata(event) for event in eachsplit(body, r"\r?\n\r?\n") if occursin(r"(?m)^data:", event))
        only(message for message in messages if haskey(message, :id))
    else
        jsoninput(body)
    end
end

function search(::Val{:mcp}, plan, headers, query, settings)
    function send(fields, extra=())
        auth = (headers..., "Accept" => "application/json, text/event-stream", extra...)
        searchpost(plan, auth, (; jsonrpc="2.0", fields...), settings.responses)
    end
    params = (; protocolVersion=ACCOUNT_SETTINGS.mcp.protocol, capabilities=(;), clientInfo=(name="jf", version=string(APP_VERSION)))
    response = send((; id=1, method="initialize", params))
    version = searchreply(response).result.protocolVersion
    session = ("MCP-Protocol-Version" => version, ("Mcp-Session-Id" => id for id in HTTP.headers(response, "Mcp-Session-Id"))...)
    send((; method="notifications/initialized"), session)
    tool = only(searchreply(send((; id=2, method="tools/list"), session)).result.tools)
    arguments = (; Symbol(only(tool.inputSchema.required)) => query)
    searchreply(send((; id=3, method="tools/call", params=(; tool.name, arguments)), session))
end
