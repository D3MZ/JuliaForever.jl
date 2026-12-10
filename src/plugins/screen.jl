struct Screen <: AbstractDisplay end

const SCREEN_TARGET = Base.ScopedValues.ScopedValue{Union{Nothing,AbstractDisplay}}(nothing)

Base.display(::Screen, value) = displayscreen(SCREEN_TARGET[], value)
displayscreen(screen::AbstractDisplay, value) = display(screen, value)
displayscreen(::Nothing, value) = (; error="This client has no active workspace display.")

screenagent(agent, adapter, instructions; bindings=(;)) = screenagent(agent, get(agent.plugins, :screen, nothing), get(agent.plugins, :code, nothing), get(agent.settings.tools, :julia, nothing), adapter, instructions, bindings)
screenagent(agent, screen, code, tool, adapter, instructions, bindings) = agent

function screenagent(agent, screen::Screen, code::CodeMode, tool::ToolSpec, adapter, instructions, bindings)
    julia = ToolSpec(tool.name, tool.description * " Use `screen` for workspace views.", tool.parameters, tool.plan, tool.owner)
    callback = request -> adapter(request.session) do
        withworkspace(code, request.session.id) do scope
            isdefined(scope, :screen) || Core.eval(scope, :(const screen = $screen))
            for (name, value) in pairs(bindings)
                isdefined(scope, name) || Core.eval(scope, :(const $name = $value))
            end
            evaluatecode(scope, request)
        end
    end
    settings = merge(agent.settings, (; system=agent.settings.system * "\n\n" * instructions, tools=merge(agent.settings.tools, (; julia))))
    AgentSpec(merge(agent.plugins, (; code=callback)), settings)
end

builtin!(:screen, _ -> Screen(); name="Screen", description="Let the agent display inline output or mount a workspace view.", category="Interfaces")
