struct AgentSpec{P,E,C}
    policy::P
    execute::E
    commit::C
end

struct Run{A,I}
    agent::A
    initial::Session
    input::I
    id::Symbol
end

Run(agent::AgentSpec, session::Session, input::Union{Event,Nothing}=nothing; id::Symbol=session.id) = Run(agent, session, input, id)

Base.IteratorSize(::Type{<:Run}) = Base.SizeUnknown()
Base.IteratorEltype(::Type{<:Run}) = Base.HasEltype()
Base.eltype(::Type{<:Run}) = Session
Base.isdone(::Run) = false
Base.isdone(run::Run, session::Session) = run.agent.policy(session) === ()
Base.iterate(run::Run) = beginrun(run, run.input)
Base.iterate(run::Run, session::Session) = advance(run, session, run.agent.policy(session))

beginrun(run::Run, input::Event) = commitstep(run, run.initial, (input,))
beginrun(run::Run, ::Nothing) = (run.initial, run.initial)

advance(::Run, ::Session, ::Tuple{}) = nothing
advance(run::Run, session::Session, actions::Tuple{Action,Vararg{Action}}) = commitstep(run, session, run.agent.execute(session, actions))

function commitstep(run::Run, session::Session, events::Tuple{Event,Vararg{Event}})
    commit = Commit(run.id, session, events)
    next = restore(commit)
    run.agent.commit(commit)
    (next, next)
end
