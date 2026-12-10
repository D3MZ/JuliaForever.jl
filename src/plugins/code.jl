struct CodeMode
    workspaces::Base.Lockable{Dict{Symbol,Base.Lockable{Module,ReentrantLock}},ReentrantLock}
end

CodeMode() = CodeMode(Base.Lockable(Dict{Symbol,Base.Lockable{Module,ReentrantLock}}()))

const TOOL_SESSION = Base.ScopedValues.ScopedValue{Session}()

function codeworkspace()
    scope = Module(gensym(:Workspace))
    lookup = Base.Fix1(toolresult, scope)
    Core.eval(scope, :(const toolresult = $lookup))
    Core.eval(scope, :(const sessionhistory = $sessionhistory))
    Base.Lockable(scope)
end

function withworkspace(f, code::CodeMode, session::Symbol)
    workspace = lock(code.workspaces) do workspaces
        get!(codeworkspace, workspaces, session)
    end
    lock(f, workspace)
end

resultbinding(id) = Symbol("#toolresult#", id)
toolresults(::Event) = ()
toolresults(event::ToolsCompleted) = event.results

Base.@nospecializeinfer function toolvalue(@nospecialize(history::Tuple), id)
    for index in lastindex(history):-1:firstindex(history), result in toolresults(history[index])
        result.id === id && return result.value
    end
    throw(KeyError(id))
end

restoredvalue(value) = value
restoredvalue(value::ToolReference) = throw(ArgumentError("Julia result $(value.ref) is no longer live. Rerun its cell."))

sessionhistory() = TOOL_SESSION[].history

function toolresult(scope, ref)
    id = Symbol(ref)
    value = toolvalue(sessionhistory(), id)
    binding = resultbinding(id)
    isdefined(scope, binding) ? getglobal(scope, binding) : restoredvalue(value)
end

function evaluatecode(scope, request)
    Base.ScopedValues.with(TOOL_SESSION => request.session) do
        value = Core.eval(scope, Meta.parseall(request.arguments.code))
        Base.invokelatest(cellresult, scope, value, get(request, :call_id, nothing), get(request, :result_bytes, nothing), get(request.arguments, :display, false))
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

builtin!(:code, _ -> CodeMode(); name="Julia workspace", description="Evaluate Julia in a persistent session workspace.", category="Tools",
    tools=(
        julia=ToolSpec(:julia, "Evaluate Julia in this session's persistent workspace. Use `toolresult(id)` with an earlier tool's `ref` to get its original value. Collections return references; use `display=true` to show a small value or slice.", parameters((code=STRINGPROPERTY, display=BOOLEANPROPERTY); required=(:code,)), arguments -> Invocation{:code}(:evaluate, arguments)),
    ))
