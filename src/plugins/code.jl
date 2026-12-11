struct CodeMode
    workspaces::Lockable{Dict{Symbol,Lockable{Module,ReentrantLock}},ReentrantLock}
end

CodeMode() = CodeMode(Lockable(Dict{Symbol,Lockable{Module,ReentrantLock}}()))

struct ToolScope{R}
    run::R
    session::Session
    parent::Symbol
end

struct ToolExecution{C,R}
    parent::Symbol
    call::C
    result::R
end

const TOOL_SCOPE = ScopedValues.ScopedValue{ToolScope}()

tools(name::Symbol; arguments...) = tools(TOOL_SCOPE[], name, (; arguments...))

function tools(scope::ToolScope, name, arguments)
    call = ToolCall(gensym(name), name, arguments)
    result = execute(scope, call, all(signal[] for signal in scope.run.control))
    put!(scope.run, ActionResult(call.id, ToolExecution(scope.parent, call, result)))
    read(scope.run.agent.objects, result.value)
end

execute(scope::ToolScope, call, running::Bool) = execute(scope, call, Val(running))
execute(scope::ToolScope, call, ::Val{true}) = executetool(scope.run, scope.session, call, performchild)
execute(scope::ToolScope, call, ::Val{false}) = ToolResult(call.id, Output(scope.run.agent.objects, ToolFailure("Run stopped.", String[]), resultbudget(scope.run.agent.settings)))

performchild(run, session, invocation, id) = perform(run, session, invocation, id)
performchild(run, session, ::Invocation{:code}, id) = ToolFailure("Evaluate Julia directly in the current cell.", String[])

contextstep!(history::Vector{Event}, ::ActionResult{<:ToolExecution}) = history
eventtext(event::ActionResult{<:ToolExecution}) = string(event.value.call.name, " (", event.value.call.id, ") inside ", event.value.parent)

sessionhistory() = TOOL_SCOPE[].session.history

function codeworkspace()
    scope = Module(gensym(:Workspace))
    Core.eval(scope, :(const sessionhistory = $sessionhistory))
    Core.eval(scope, :(const tools = $tools))
    for type in (Arguments, Job, Dependency, Scheduler, Local, Remote)
        Core.eval(scope, Expr(:const, Expr(:(=), nameof(type), QuoteNode(type))))
    end
    Core.eval(scope, :(const submit = $submit))
    Lockable(scope)
end

function withworkspace(f, code, session)
    workspace = lock(code.workspaces) do workspaces
        get!(codeworkspace, workspaces, session)
    end
    lock(f, workspace)
end

function evaluatecode(scope, request)
    agent = request.run.agent
    ScopedValues.with(TOOL_SCOPE => ToolScope(request.run, request.session, request.call_id)) do
        Core.eval(scope, Expr(:(=), :agent, QuoteNode(agent)))
        Core.eval(scope, Expr(:(=), :objects, QuoteNode(agent.objects)))
        value = Core.eval(scope, Meta.parseall(request.arguments.code))
        invokelatest(Output, agent.objects, value, resultbudget(agent.settings), Val(something(request.arguments.display, false)))
    end
end

function Output(objects::Objects, value, bytes, ::Val{false})
    object = write(objects, value)
    Output(object, preview(value, object, bytes))
end

function Output(objects::Objects, value, bytes, ::Val{true})
    object = write(objects, value)
    text = sprint(show, MIME"text/plain"(), value; context=:limit => true)
    Output(object, preview(text, object, bytes))
end

Output(objects::Objects, value::Union{ImagePage,ShellImage}, bytes, ::Val{true}) = Output(objects, value, bytes, Val(false))
Output(objects::Objects, value, bytes) = Output(objects, value, bytes, Val(false))
Output(objects::Objects, value::Output, bytes) = value
Base.read(objects::Objects, output::Output) = read(objects, output.object)
Base.show(io::IO, output::Output) = show(io, output.preview)

preview(value, object, ::Nothing) = value
preview(value, object, bytes::Int) = object
preview(value::Union{AbstractString,AbstractChar,Symbol,Number,Nothing,Missing,NamedTuple,Tuple}, object, bytes::Int) = remaining(value, bytes) >= 0 && ncodeunits(tooloutput(value)) <= bytes ? value : object
preview(value::Union{TextPage,ImagePage,ShellOutput,ShellImage,Asset}, object, bytes::Int) = value
preview(value::ToolFailure, object, bytes::Int) = preview((; error=value.error, stack=Tuple(value.stack)), object, bytes)

(code::CodeMode)(request) = withworkspace(scope -> evaluatecode(scope, request), code, request.session.id)

@kwdef struct Evaluate <: Arguments
    code::String
    display::Union{Nothing,Bool} = nothing
end

component(::Type{CodeMode}, options) = CodeMode()
componentname(::Type{CodeMode}) = :code
componenttools(::Type{CodeMode}) = (
    julia=Capability(:code, :julia, "Evaluate Julia in this session's persistent workspace. Compose registered capabilities with tools(:read; path=\"file\"). Read durable native results with read(objects, digest). Use submit(agent.scheduler, Job(f, arguments...)) and Dependency(handle) for computation. Join submitted jobs before returning. sessionhistory() reads original events. Return the shell result to attach its images; display=true formats other values. Return durable data.", Evaluate; operation=:evaluate),
)
componenttitle(::Type{CodeMode}) = "Julia workspace"
