struct Agent{C,K,O,J,P,S}
    context::C
    capabilities::K
    objects::O
    scheduler::Scheduler{Local}
    journal::J
    plugins::P
    settings::S
end

function Agent(plugins, settings; scheduler::Scheduler{Local}=Scheduler(Local()))
    capabilities = map(capability -> Capability(capability, plugins[capability.owner]), settings.tools)
    Agent(plugins.context, capabilities, plugins.journal.objects, scheduler, plugins.journal, plugins, settings)
end

struct InferenceRequest{M,T,K,H,O,C,R}
    history::Vector{Event}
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
end

function (agent::Agent)(::Type{T}, prompt::AbstractString) where T
    settings = merge(agent.settings, (; system=agent.settings.system * "\nReturn JSON matching this result schema:\n" * JSON.json(schema(T))))
    child = Agent(agent.plugins, settings; scheduler=agent.scheduler)
    session = fetch(submit(child, Session(Symbol(uuid4())), UserMessage(prompt)))
    parse(T, step(session.history))
end

Base.parse(::Type{T}, response::FinalResponse) where T = decode(T, jsoninput(response.content))
Base.parse(::Type{T}, failure::Failure) where T = throw(ErrorException(eventtext(failure)))
