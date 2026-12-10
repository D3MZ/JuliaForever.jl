# A Fast-model request is a single, tool-free inference under the configured
# provider login. It does not inherit agent instructions, tools, or a journal.
fastsettings(settings) = get(settings, :fast, DEFAULTS.fast)
fastenabled(settings) = !isempty(fastsettings(settings).model)

function fastreply(agent, instructions, input)
    settings, plugins = agent.settings, agent.plugins
    fastenabled(settings) || return nothing
    fast = fastsettings(settings)
    model = Model(; merge(modelvalues(settings.model), (; fast.model, fast.thinking, options=(;)))...)
    try
        headers = plugins.authentication(settings.authentication)
        request = (; model, history=(UserMessage(input),), system=instructions, tools=(), headers, options=(;), responses=get(settings, :responses, ResponseSettings()))
        response = plugins.provider(request, Returns(nothing))
        response isa FinalResponse && response.content isa AbstractString && !isempty(strip(response.content)) ? String(strip(response.content)) : nothing
    catch error
        error isa InterruptException && rethrow()
        nothing  # Fast-model failures leave regular inference and tool execution alone.
    end
end

function terminaltext(text, keep=c -> !iscntrl(c) || c in ('\n', '\t'))
    allowed(c) = isvalid(c) && keep(c)
    all(allowed, text) ? String(text) : filter(allowed, text)
end
firstchars(text, count) = first(text, min(length(text), count))

function describecall(agent, call::ToolCall)
    fastenabled(agent.settings) || return nothing
    instructions = get(agent.settings, :instructions, DEFAULTS.instructions)
    reply = fastreply(agent, instructions.tool_label, "$(call.name): $(firstchars(tooloutput(call.arguments), instructions.tool_label_chars))")
    reply === nothing && return nothing
    entry = try
        JSON.parse(reply)
    catch error
        error isa ArgumentError || rethrow()
        return nothing
    end
    entry isa AbstractDict && length(entry) == 1 || return nothing
    label = get(entry, "label", nothing)
    label isa AbstractString || return nothing
    caption = strip(terminaltext(label))
    isempty(caption) ? nothing : String(caption)
end
