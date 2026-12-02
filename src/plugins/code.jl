struct CodeMode
    workspaces::Base.Lockable{Dict{Symbol,Base.Lockable{Module,ReentrantLock}},ReentrantLock}
end

CodeMode() = CodeMode(Base.Lockable(Dict{Symbol,Base.Lockable{Module,ReentrantLock}}()))

function (code::CodeMode)(request)
    workspace = lock(code.workspaces) do workspaces
        get!(workspaces, request.session.id) do
            Base.Lockable(Module(gensym(:Workspace)))
        end
    end
    lock(workspace) do scope
        value = Core.eval(scope, Meta.parseall(request.arguments.code))
        sprint(show, MIME"text/plain"(), value)
    end
end
