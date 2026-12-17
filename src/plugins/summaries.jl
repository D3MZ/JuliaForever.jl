fastsettings(settings) = get(settings, :fast, DEFAULTS.fast)
fastenabled(settings) = !isempty(fastsettings(settings).model)

fastreply(agent, instructions, input) = fastenabled(agent.settings) ? fasttext(requestreply(agent, fastsettings(agent.settings), instructions, input)) : ""

function requestreply(agent, selection, instructions, input)
    settings, plugins = agent.settings, agent.plugins
    model = Model(; settingsfields(settings.model)..., selection.model, selection.thinking, options=(;), cache_affinity=false)
    headers = plugins.authentication(settings.authentication)
    request = (; model, history=(UserMessage(input),), system=instructions, tools=(), headers, options=(;), responses=get(settings, :responses, ResponseSettings()))
    plugins.provider(request, identity)
end

fasttext(response) = ""
fasttext(response::FinalResponse{<:AbstractString}) = String(strip(response.content))

function sanitize(text, keep=c -> !iscntrl(c) || c in ('\n', '\t'))
    allowed(c) = isvalid(c) && keep(c)
    all(allowed, text) ? String(text) : filter(allowed, text)
end

function describecall(agent, call::ToolCall)
    instructions = get(agent.settings, :instructions, DEFAULTS.instructions)
    input = "$(call.name): $(first(tooloutput(call.arguments), instructions.tool_label_chars))"
    join(split(sanitize(fastreply(agent, instructions.tool_label, input))), ' ')
end
