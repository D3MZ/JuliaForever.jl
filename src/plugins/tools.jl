toolplan(request) = request.catalog[request.call.name].plan(request.call.arguments)
toolschema(tool::ToolSpec) = (; tool.name, tool.description, tool.parameters)
toolcatalog(tools::NamedTuple) = map(toolschema, values(tools))

const STRINGPROPERTY = (type="string",)
const INTEGERPROPERTY = (type="integer",)
parameters(properties; required=Tuple(keys(properties))) = (type="object", properties, required=String.(required))

function basetools()
    (
        read=ToolSpec(:read, "Read a UTF-8 file.", parameters((path=STRINGPROPERTY,)), arguments -> Invocation{:files}(:read, arguments)),
        write=ToolSpec(:write, "Write a UTF-8 file.", parameters((path=STRINGPROPERTY, content=STRINGPROPERTY)), arguments -> Invocation{:files}(:write, arguments)),
        list=ToolSpec(:list, "List files in a directory.", parameters((path=STRINGPROPERTY,)), arguments -> Invocation{:files}(:list, arguments)),
        search=ToolSpec(:search, "Find text in UTF-8 files under a directory.", parameters((path=STRINGPROPERTY, text=STRINGPROPERTY)), arguments -> Invocation{:files}(:search, arguments)),
        shell=ToolSpec(:shell, "Run a shell command in the workspace.", parameters((command=STRINGPROPERTY,)), arguments -> Invocation{:shell}(:run, arguments)),
        julia=ToolSpec(:julia, "Evaluate Julia in this session's persistent workspace; return the last value.", parameters((code=STRINGPROPERTY,)), arguments -> Invocation{:code}(:evaluate, arguments)),
        spawn=ToolSpec(:spawn, "Start an independent agent with a unique name identifying its session and run; inherit only the first through events when explicitly supplied, otherwise start with empty history. Return its handle ID immediately.", parameters((name=STRINGPROPERTY, prompt=STRINGPROPERTY, through=INTEGERPROPERTY); required=(:name, :prompt)), arguments -> Invocation{:spawn}(:spawn, arguments)),
        agentresult=ToolSpec(:agentresult, "Read a spawned agent's result explicitly.", parameters((name=STRINGPROPERTY,)), arguments -> Invocation{:spawn}(:result, arguments)),
        agents=ToolSpec(:agents, "List this run's child task states.", parameters((;)), arguments -> Invocation{:spawn}(:status, arguments)),
    )
end

struct FileTools
    root::String
end

(files::FileTools)(request) = fileoperation(files.root, Val(request.operation), request.arguments)
fileoperation(root, ::Val{:read}, arguments) = read(joinpath(root, arguments.path), String)
fileoperation(root, ::Val{:list}, arguments) = readdir(joinpath(root, arguments.path))

function fileoperation(root, ::Val{:write}, arguments)
    path = joinpath(root, arguments.path)
    mkpath(dirname(path))
    write(path, arguments.content)
    (; path=arguments.path, bytes=ncodeunits(arguments.content))
end

function fileoperation(root, ::Val{:search}, arguments)
    directory = joinpath(root, arguments.path)
    [(path=relpath(joinpath(folder, name), root), line=index, text=line) for (folder, _, names) in walkdir(directory) for name in names for (index, line) in enumerate(eachline(joinpath(folder, name))) if occursin(arguments.text, line)]
end

struct ShellTools
    root::String
end

(shell::ShellTools)(request) = read(Cmd(Cmd([get(ENV, "SHELL", "/bin/sh"), "-c", request.arguments.command]); dir=shell.root), String)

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
