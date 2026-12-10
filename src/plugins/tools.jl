toolplan(request) = request.catalog[request.call.name].plan(request.call.arguments)
toolschema(tool::ToolSpec) = (; tool.name, tool.description, tool.parameters)
toolcatalog(tools::NamedTuple) = map(toolschema, values(tools))

const STRINGPROPERTY = (type="string",)
const INTEGERPROPERTY = (type="integer",)
const BOOLEANPROPERTY = (type="boolean",)
parameters(properties; required=Tuple(keys(properties))) = (type="object", properties, required=String.(required))

function basetools()
    (
        read=ToolSpec(:read, "Read a local text file or image (JPEG, PNG, GIF, WebP, BMP). Images are sent as attachments. Text reads are bounded; follow the continuation offset if needed.", parameters((path=STRINGPROPERTY, offset=(type="integer", description="One-based starting line"), limit=(type="integer", minimum=0, description="Maximum lines to read"), start_line=INTEGERPROPERTY, end_line=INTEGERPROPERTY); required=(:path,)), arguments -> Invocation{:files}(:read, arguments)),
        write=ToolSpec(:write, "Write a UTF-8 file.", parameters((path=STRINGPROPERTY, content=STRINGPROPERTY)), arguments -> Invocation{:files}(:write, arguments)),
        edit=ToolSpec(:edit, "Replace exact, unique text in an existing UTF-8 file. All edits match the original file and must not overlap.", parameters((path=STRINGPROPERTY, edits=(type="array", items=parameters((oldText=STRINGPROPERTY, newText=STRINGPROPERTY))))), arguments -> Invocation{:files}(:edit, arguments)),
        list=ToolSpec(:list, "List files in a directory (defaults to the workspace).", parameters((path=STRINGPROPERTY,); required=()), arguments -> Invocation{:files}(:list, arguments)),
        search=ToolSpec(:search, "Find literal text in a UTF-8 file or recursively under a directory.", parameters((path=STRINGPROPERTY, text=STRINGPROPERTY)), arguments -> Invocation{:files}(:search, arguments)),
        shell=ToolSpec(:shell, "Run a shell command from the workspace root. Returns combined stdout and stderr. Set image to view a generated screenshot or render in the same call. When output is truncated, use read on the full log path.", parameters((command=STRINGPROPERTY, timeout=(type="number", description="Time limit in seconds; zero means no timeout"), image=(type="string", description="Path of an output image to view after a successful command")); required=(:command,)), arguments -> Invocation{:shell}(:run, arguments)),
        julia=ToolSpec(:julia, "Evaluate Julia in this session's persistent workspace. Use `toolresult(id)` with an earlier tool's `ref` to get its original value. Collections return references; use `display=true` to show a small value or slice.", parameters((code=STRINGPROPERTY, display=BOOLEANPROPERTY); required=(:code,)), arguments -> Invocation{:code}(:evaluate, arguments)),
        spawn=ToolSpec(:spawn, "Start an independent agent with a unique name identifying its session and run; inherit only the first through events when explicitly supplied, otherwise start with empty history. Return its handle ID immediately. Its reply arrives automatically in the conversation.", parameters((name=STRINGPROPERTY, prompt=STRINGPROPERTY, through=INTEGERPROPERTY); required=(:name, :prompt)), arguments -> Invocation{:spawn}(:spawn, arguments)),
        agentresult=ToolSpec(:agentresult, "Read a spawned agent's result explicitly.", parameters((name=STRINGPROPERTY,)), arguments -> Invocation{:spawn}(:result, arguments)),
        agents=ToolSpec(:agents, "List this run's child task states.", parameters((;)), arguments -> Invocation{:spawn}(:status, arguments)),
    )
end
