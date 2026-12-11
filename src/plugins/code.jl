struct CodeMode
    workspaces::Lockable{Dict{Symbol,Lockable{Module,ReentrantLock}},ReentrantLock}
end

CodeMode() = CodeMode(Lockable(Dict{Symbol,Lockable{Module,ReentrantLock}}()))

struct ToolScope{R}
    run::R
    session::Session
    parent::Symbol
end

ToolScope(run, session, ::Nothing) = ToolScope(run, session, gensym(:julia))

struct ToolExecution{C,R}
    parent::Symbol
    call::C
    result::R
end

const TOOL_SESSION = ScopedValues.ScopedValue{Session}()
const TOOL_SCOPE = ScopedValues.ScopedValue{Union{Nothing,ToolScope}}(nothing)

toolcall(name::Symbol; arguments...) = toolcall(TOOL_SCOPE[], name, (; arguments...))
toolcall(::Nothing, name, arguments) = (; error="Registered tools require an active run.")

function toolcall(scope::ToolScope, name, arguments)
    call = ToolCall(gensym(name), name, arguments)
    result = all(signal[] for signal in scope.run.control) ? executetool(scope.run, scope.session, call, performchild) : ToolResult(call.id, (; error="Run stopped."))
    put!(scope.run, ActionResult(call.id, ToolExecution(scope.parent, call, result)))
    result.value
end

performchild(run, session, invocation, id) = perform(run, session, invocation, id)
performchild(run, session, ::Invocation{:code}, id) = (; error="Run Julia directly in the current cell; recursive Julia tool calls are unavailable.")

toolsettings(run, session, ::Val{:code}, id) = (; toolscope=ToolScope(run, session, id))

contextstep!(history::Vector{Event}, ::ActionResult{<:ToolExecution}) = history
toolresults(event::ActionResult{<:ToolExecution}) = (event.value.result,)
eventtext(event::ActionResult{<:ToolExecution}) = string(event.value.call.name, " (", event.value.call.id, ") inside ", event.value.parent)

function codeworkspace()
    scope = Module(gensym(:Workspace))
    lookup = Fix1(toolresult, scope)
    Core.eval(scope, :(const toolresult = $lookup))
    Core.eval(scope, :(const sessionhistory = $sessionhistory))
    Core.eval(scope, :(const tools = $toolcall))
    Lockable(scope)
end

function withworkspace(f, code, session)
    workspace = lock(code.workspaces) do workspaces
        get!(codeworkspace, workspaces, session)
    end
    lock(f, workspace)
end

resultbinding(id) = Symbol("#toolresult#", id)
toolresults(::Event) = ()
toolresults(event::ToolsCompleted) = event.results

@nospecializeinfer function toolvalue(@nospecialize(history::Tuple), id)
    found = nothing
    for index in lastindex(history):-1:firstindex(history), result in toolresults(history[index])
        if result.id === id
            found = result
            break
        end
    end
    found === nothing ? throw(KeyError(id)) : found.value
end

restoredvalue(value) = value
restoredvalue(value::ToolReference) = throw(ArgumentError("Julia result $(value.ref) is no longer live; rerun its cell."))

sessionhistory() = TOOL_SESSION[].history

function toolresult(scope, ref)
    id = Symbol(ref)
    value = toolvalue(sessionhistory(), id)
    binding = resultbinding(id)
    isdefined(scope, binding) ? getglobal(scope, binding) : restoredvalue(value)
end

function evaluatecode(scope, request)
    ScopedValues.with(TOOL_SESSION => request.session, TOOL_SCOPE => get(request, :toolscope, nothing)) do
        value = Core.eval(scope, Meta.parseall(request.arguments.code))
        invokelatest(cellresult, scope, value, get(request, :call_id, nothing), get(request, :result_bytes, nothing), get(request.arguments, :display, false))
    end
end

cellresult(scope, value, ::Nothing, bytes, display) = cellview(value, nothing, nothing, display)
function cellresult(scope, value, id, bytes, display)
    Core.eval(scope, Expr(:(=), resultbinding(id), QuoteNode(value)))
    cellview(value, id, bytes, display)
end

cellview(value, id, ::Nothing, display) = sprint(show, MIME"text/plain"(), value)
cellview(value, id, bytes, display) = display || inlinecell(value, bytes) ? displaycell(value, id, bytes) : reference(id, value, bytes)

inlinecell(value, bytes) = false
inlinecell(value::Union{AbstractString,AbstractChar,Symbol,Number,Nothing,Missing,Tuple,NamedTuple}, bytes) = remaining(value, bytes) >= 0

function displaycell(value, id, bytes)
    buffer = IOBuffer(; maxsize=bytes + (bytes < typemax(Int)))
    show(IOContext(buffer, :limit => true), MIME"text/plain"(), value)
    position(buffer) <= bytes ? String(take!(buffer)) : reference(id, value, bytes)
end

(code::CodeMode)(request) = withworkspace(scope -> evaluatecode(scope, request), code, request.session.id)

component(::Type{CodeMode}, options) = CodeMode()
componentname(::Type{CodeMode}) = :code
componenttools(::Type{CodeMode}) = (
        julia=ToolSpec(:code, :julia, "Evaluate Julia in this session's persistent workspace. Call registered tools with `tools(:read; path=\"file\")`; compose their native results in Julia and return only the needed output. Calls are synchronous; await any tasks you spawn. Recursive Julia calls are unavailable. Retrieve original results with `toolresult(ref)`. Collections return references; `display=true` shows a small value or slice.", (code=STRINGPROPERTY, display=BOOLEANPROPERTY); required=(:code,), operation=:evaluate),
    )
componenttitle(::Type{CodeMode}) = "Julia workspace"
