struct Agent{C,K,O,J,P,S}
    context::C
    capabilities::K
    objects::O
    scheduler::Scheduler{Local}
    journal::J
    plugins::P
    settings::S
end

isavailable(plugin, settings) = true
function Agent(plugins, settings; scheduler::Scheduler{Local}=Scheduler(Local()))
    tools = filter(tool -> isavailable(plugins[tool.owner], settings), settings.tools)
    capabilities = map(tool -> Capability(tool, plugins[tool.owner]), tools)
    Agent(plugins.context, capabilities, plugins.journal.objects, scheduler, plugins.journal, plugins, settings)
end

struct InferenceRequest{M,T,K,H,O,C,R,W,E}
    history::E
    model::M
    system::String
    tools::T
    skills::K
    headers::H
    options::O
    result_bytes::Union{Nothing,Int}
    conversation_id::C
    workdir::Union{Nothing,String}
    responses::R
    hosted::W
end

function (agent::Agent)(::Type{T}, prompt::AbstractString) where T
    settings = merge(agent.settings, (; system=agent.settings.system * "\nReturn JSON matching this result schema:\n" * JSON.json(schema(T))))
    child = Agent(agent.plugins, settings; scheduler=agent.scheduler)
    session = fetch(submit(child, Session(Symbol(uuid4())), UserMessage(prompt); observe=identity))
    parse(T, step(session.history))
end

Base.parse(::Type{T}, response::FinalResponse) where T = decode(T, jsoninput(response.content))
