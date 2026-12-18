struct Screen <: AbstractDisplay end

struct ScreenChange{T} <: Event
    value::T
end

struct ScreenReset <: Event end

const ScreenEvent = Union{ScreenChange,ScreenReset}
isreceipt(::ScreenEvent) = true
iscontext(::ScreenEvent) = false

const SCREEN_TARGET = ScopedValues.ScopedValue{Union{Nothing,AbstractDisplay}}(nothing)

Base.display(::Screen, value) = display(SCREEN_TARGET[], value)
Base.display(::Screen, mime::MIME, value) = display(SCREEN_TARGET[], mime, value)

struct Scene{I,P}
    inline::Vector{I}
    panels::Vector{Pair{Symbol,P}}
end

Scene{I,P}() where {I,P} = Scene(I[], Pair{Symbol,P}[])
Base.copy(scene::Scene) = Scene(copy(scene.inline), copy(scene.panels))

function Base.push!(scene::Scene, output)
    index = searchsortedlast(scene.inline, output; by=item -> item.anchor)
    insert!(scene.inline, index + 1, output)
    scene
end

function Base.push!(scene::Scene, entry::Pair{Symbol})
    panels = scene.panels
    index = something(findfirst(panel -> first(panel) === first(entry), panels), length(panels) + 1)
    splice!(panels, index:min(index, length(panels)), last(entry) === nothing ? () : (entry,))
    scene
end

screenagent(agent, adapter, instructions::Symbol; bindings=(;)) = screenagent(agent, get(agent.plugins, :screen, nothing), get(agent.plugins, :code, nothing), get(agent.settings.tools, :julia, nothing), adapter, get(agent.settings, :instructions, DEFAULTS.instructions)[instructions], bindings)
screenagent(agent, screen, code, tool, adapter, instructions, bindings) = agent

function screenagent(agent, screen::Screen, code::CodeMode, tool::Capability, adapter, instructions, bindings)
    julia = Capability(tool, tool.callback; description=tool.description * " Use `screen` for workspace views.")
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
    Agent(merge(agent.plugins, (; code=callback)), settings; scheduler=agent.scheduler)
end

component(::Type{Screen}, options) = Screen()
dependencies(::Type{Screen}) = (:code,)
componentcategory(::Type{Screen}) = "Interfaces"
