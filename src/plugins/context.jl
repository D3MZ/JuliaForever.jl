contextstep!(history::Vector{Event}, event::Event) = push!(history, event)
contextstep!(history::Vector{Event}, event::ContextChanged) = push!(empty!(history), UserMessage(event.content))

# The same chronological reduction as contextmap composition, with one local
# accumulator. History length must not become part of the compiled reducer.
Base.@nospecializeinfer function contexthistory(@nospecialize(history::Tuple))
    projected = Event[]
    sizehint!(projected, length(history))
    for index in 1:length(history)
        contextstep!(projected, history[index])
    end
    Tuple(projected)
end

Base.@nospecializeinfer function context(@nospecialize(request))
    instructions = join((request.system, (skill.content for skill in request.skills)...), "\n\n")
    (; request.model, history=contexthistory(request.history), system=instructions, request.tools, request.headers, request.options)
end
