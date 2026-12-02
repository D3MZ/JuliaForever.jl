struct CodeMode
    workspaces::Base.Lockable{Dict{Symbol,Base.Lockable{Module,ReentrantLock}},ReentrantLock}
end

CodeMode() = CodeMode(Base.Lockable(Dict{Symbol,Base.Lockable{Module,ReentrantLock}}()))

function withworkspace(f, code::CodeMode, session::Symbol)
    workspace = lock(code.workspaces) do workspaces
        get!(workspaces, session) do
            Base.Lockable(Module(gensym(:Workspace)))
        end
    end
    lock(f, workspace)
end

evaluatecode(scope, source) = Base.invokelatest(sprint, show, MIME"text/plain"(), Core.eval(scope, Meta.parseall(source)))
(code::CodeMode)(request) = withworkspace(scope -> evaluatecode(scope, request.arguments.code), code, request.session.id)
