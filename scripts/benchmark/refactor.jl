using JuliaForever
import JSON

function repeated(operation::Operation, count) where Operation
    result = operation()
    for _ in 2:count
        result = operation()
    end
    result
end

median(values) = sort(collect(values))[cld(length(values), 2)]

function measure(name, operation; repetitions=100, samples=21)
    repeated(operation, 3)
    trials = map(1:samples) do _
        GC.gc()
        trial = @timed repeated(operation, repetitions)
        (; nanoseconds=trial.time * 1e9 / repetitions, bytes=trial.bytes / repetitions)
    end
    (; name, repetitions, samples, nanoseconds=median(trial.nanoseconds for trial in trials), bytes=median(trial.bytes for trial in trials), trials)
end

benchmarkreply(::Nothing) = ToolRequests((ToolCall(:calculation, :julia, (; code="sum(1:100)")),))
benchmarkreply(::Int) = FinalResponse("5050")
benchmarkprovider(request, emit) = benchmarkreply(findlast(event -> event isa ToolsCompleted, request.history))

function replaceprofile(registry)
    callback = pluginprofile(registry).plugins.callback === identity ? string : identity
    updateplugins!(registry, (; callback))
end

function benchmark(directory, samples)
    tools = (ToolCall(:lookup, :julia, (; code="1 + 1")),)
    objects = JuliaForever.MemoryObjects()
    value = JuliaForever.Output(objects, 2, 2048)
    output = ToolsCompleted((ToolResult(:lookup, value),))
    history = Tuple(Iterators.flatten((UserMessage("Compute $index"), ToolRequests(tools), output, FinalResponse("2")) for index in 1:250))
    source = Session(:history, history)
    text = repeat("αβγ result 123456\n", 2000)
    bytes = codeunits(text)
    write(joinpath(directory, "fixture.txt"), text)
    files = FileTools(directory)
    registry = PluginRegistry((; callback=identity))
    plugins = merge(baseplugins(; root=directory, directory), (; journal=MemoryJournal(), provider=(request, emit) -> FinalResponse("completed"), authentication=Returns(()), logging=identity))
    agent = Agent(plugins, defaultsettings())
    toolagent = Agent(merge(plugins, (; provider=benchmarkprovider)), agent.settings)
    host = Host(agent)
    snapshot = terminalview(Session(:main, history[1:12]); draft="Review the next change", status="Complete")
    markdown = "A **response** with a [link](https://example.com) and `code`.\n\n| field | value |\n| --- | --- |\n| one | two |"
    messages = [JuliaForever.jsonevent(iseven(index) ? FinalResponse(markdown) : UserMessage(markdown)) for index in 1:100]
    conversation = merge(JuliaForever.emptywebsession("main"), (; events=messages))
    browser = (; active="main", sessions=(conversation,), model=(; id="fixture", protocol="openai"), components=())
    [
        measure("context_1000_events", () -> contexthistory(history, 2048); repetitions=100, samples),
        measure("append_1000_events", () -> appendhistory(source, (UserMessage("next"),)); repetitions=100, samples),
        measure("read_native_result", () -> read(objects, value); repetitions=1000, samples),
        measure("page_2000_lines", () -> JuliaForever.pageend(bytes, 2000, 50 * 1024); repetitions=100, samples),
        measure("read_2000_lines", () -> files(Val(:read); path="fixture.txt"); repetitions=100, samples),
        measure("registry_snapshot", () -> pluginprofile(registry); repetitions=10000, samples),
        measure("registry_replace", () -> replaceprofile(registry); repetitions=100, samples),
        measure("host_snapshot", () -> hoststate(host); repetitions=1000, samples),
        measure("offline_run", () -> fetch(submit(agent, Session(:run), UserMessage("prompt"))); repetitions=10, samples),
        measure("offline_tool_run", () -> fetch(submit(toolagent, Session(:toolrun), UserMessage("calculate"))); repetitions=10, samples),
        measure("terminal_120x36", () -> terminalbuffer(snapshot; width=120, height=36); repetitions=20, samples),
        measure("web_100_messages", () -> JuliaForever.webviews(browser); repetitions=10, samples),
        measure("web_initial_page", () -> JuliaForever.webpage(); repetitions=100, samples),
    ]
end

function main(output, samples)
    measurements = mktempdir(directory -> benchmark(directory, samples))
    root = pkgdir(JuliaForever)
    result = (; commit=readchomp(`git -C $root rev-parse HEAD`), dirty=!isempty(readchomp(`git -C $root status --porcelain`)),
        julia=string(VERSION), machine=Sys.MACHINE, cpu=Sys.CPU_NAME, threads=Threads.nthreads(:default), interactive_threads=Threads.nthreads(:interactive), measurements)
    write(output, JSON.json(result))
    foreach(measurement -> println(measurement.name, ": ", round(measurement.nanoseconds / 1000; digits=2), " μs, ", measurement.bytes, " bytes"), measurements)
    result
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS[1], parse(Int, get(ARGS, 2, "21")))
end
