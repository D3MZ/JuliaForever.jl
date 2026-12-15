fastsettings(settings) = get(settings, :fast, DEFAULTS.fast)
fastenabled(settings) = !isempty(fastsettings(settings).model)

fastreply(agent, instructions, input) = fastenabled(agent.settings) ? requestfastreply(agent, instructions, input) : ""

function requestfastreply(agent, instructions, input)
    settings, plugins = agent.settings, agent.plugins
    fast = fastsettings(settings)
    model = Model(; settingsfields(settings.model)..., fast.model, fast.thinking, options=(;), cache_affinity=false)
    try
        headers = plugins.authentication(settings.authentication)
        request = (; model, history=(UserMessage(input),), system=instructions, tools=(), headers, options=(;), responses=get(settings, :responses, ResponseSettings()))
        fasttext(plugins.provider(request, identity))
    catch error
        error isa InterruptException && rethrow()
        ""
    end
end

fasttext(response) = ""
fasttext(response::FinalResponse{<:AbstractString}) = String(strip(response.content))

function sanitize(text, keep=c -> !iscntrl(c) || c in ('\n', '\t'))
    allowed(c) = isvalid(c) && keep(c)
    all(allowed, text) ? String(text) : filter(allowed, text)
end

describecall(agent, call::ToolCall) = fastenabled(agent.settings) ? describecall(agent, call, get(agent.settings, :instructions, DEFAULTS.instructions)) : ""

function describecall(agent, call, instructions)
    reply = fastreply(agent, instructions.tool_label, "$(call.name): $(first(tooloutput(call.arguments), instructions.tool_label_chars))")
    entry = isempty(reply) ? (;) : try
        JSON.parse(reply)
    catch error
        error isa ArgumentError || rethrow()
        (;)
    end
    calllabel(entry)
end

calllabel(entry) = ""
function calllabel(entry::AbstractDict)
    label = get(entry, "label", "")
    length(entry) == 1 && label isa AbstractString ? String(strip(sanitize(label))) : ""
end
