using Test

@testset "Shared command specification preserves command behavior" begin
    harness = JuliaForever5
    names = (:new, :switch, :fork, :resume, :model, :thinking, :fastmodel, :fastthinking, :skills,
        :compact, :web, :pair, :agents, :cancel, :login, :settings, :themes, :hotkeys, :voice, Symbol("reset-ui"), :help, :quit)
    arguments = (:new, :switch, :fork, :resume, :model, :thinking, :fastmodel, :fastthinking, :skills, :compact, :web, :pair)
    @test Set(keys(harness.SLASHCOMMANDS)) == Set("/$name" for name in names)
    @test Set(harness.COMMANDS_WITH_ARGUMENTS) == Set(arguments)
    for name in names
        @test harness.command("/$name") == (name=name, argument="")
        @test harness.command("/$name first second") == (name=name, argument="first second")
    end
    @test harness.command("  /model   fixture  ") == (name=:model, argument="  fixture  ")
    @test harness.command("/unknown keep this") == (name=:submit, argument="/unknown keep this")
    @test harness.command(" ordinary text ") == (name=:submit, argument=" ordinary text ")
    @test harness.commandcompletions("/fast") == ["/fastmodel", "/fastthinking"]
    @test isempty(harness.commandcompletions("fast"))
    @test Set(split(harness.commandhelp(), " · ")) == Set(("/new NAME", "/switch NAME", "/fork NAME [THROUGH]",
        "/resume NAME", "/model ID", "/thinking LEVEL", "/fastmodel ID|off", "/fastthinking LEVEL", "/skills NAMES",
        "/agents", "/cancel", "/compact [SUMMARY]", "/login", "/settings", "/themes", "/web", "/hotkeys", "/voice", "/reset-ui", "/quit"))

    defaults = harness.mergesettings(harness.basesettings(Dict{String,String}()), harness.environmentsettings(Dict{String,String}()))
    settings = harness.resolvesettings(harness.mergesettings(defaults,
        (; model=(protocol=:openai, model="initial"), fast=(model="quick", thinking="low"))))
    saved = NamedTuple[]
    plugins = (; commands=harness.Commands())
    host = harness.Host(harness.AgentSpec(plugins, settings); savepreferences=(protocol, patch) -> push!(saved, (; protocol, patch)))
    @test harness.submit(host, "/model off") == "Model: off"
    @test harness.hoststate(host).agent.settings.fast.model == "quick"
    @test harness.submit(host, "/fastmodel off") == "Fast model disabled."
    @test harness.hoststate(host).agent.settings.model.model == "off"
    @test harness.hoststate(host).agent.settings.fast.model == ""
    @test harness.submit(host, "/fastmodel   revised  ") == "Fast model: revised"
    @test last(saved).patch == (fast=(model="revised",),)
    @test harness.submit(host, "/thinking HIGH") == "Thinking: high"
    @test harness.hoststate(host).agent.settings.fast.thinking == "low"
    @test harness.submit(host, "/thinking next") == "Thinking: xhigh"
    @test harness.submit(host, "/thinking max") == "Thinking: max"
    @test harness.submit(host, "/thinking next") == "Thinking: off"
    @test harness.submit(host, "/fastthinking MEDIUM") == "Fast thinking: medium"
    @test harness.hoststate(host).agent.settings.model.thinking == "off"
    count = length(saved)
    @test harness.submit(host, "/fastmodel bad model") == "Usage: /fastmodel ID|off"
    @test harness.submit(host, "/model") == "Usage: /model ID"
    @test startswith(harness.submit(host, "/fastthinking next"), "Usage: /fastthinking ")
    @test length(saved) == count

    plain = harness.Host(harness.AgentSpec(plugins, harness.resolvesettings(defaults));
        savepreferences=(protocol, patch) -> push!(saved, (; protocol, patch)))
    @test harness.submit(plain, "/thinking low") == "Set this provider's thinking in model.options."
    @test harness.submit(plain, "/fastthinking low") == "/fastthinking is unsupported by this provider."
    @test startswith(harness.submit(plain, "/fastthinking invalid"), "Usage: /fastthinking ")
    @test length(saved) == count
end

@testset "Typed tool plans preserve schemas and routing" begin
    harness = JuliaForever5
    tools = harness.basetools()
    routes = ((:read, :files, :read), (:write, :files, :write), (:edit, :files, :edit), (:list, :files, :list),
        (:search, :files, :search), (:shell, :shell, :run), (:julia, :code, :evaluate), (:spawn, :spawn, :spawn),
        (:agentresult, :spawn, :result), (:agents, :spawn, :status))
    for (name, role, operation) in routes
        spec = tools[name]
        invocation = spec.plan((; example="value"))
        @test spec.plan isa harness.ToolPlan{role}
        @test spec.owner == role
        @test invocation isa harness.Invocation{role}
        @test invocation.operation == operation
        @test invocation.arguments == (example="value",)
    end
    @test tools.read.parameters.required == ("path",)
    @test tools.list.parameters.required == ()
    @test tools.shell.parameters.required == ("command",)
    @test tools.julia.parameters.required == ("code",)
    @test tools.spawn.parameters.required == ("name", "prompt")
    @test tools.edit.parameters.properties.edits.items.required == ("oldText", "newText")
    custom = ToolSpec(:custom, "custom", harness.parameters((;)), identity)
    @test custom.plan === identity
    @test custom.owner === nothing
end

@testset "Run projections preserve queues and interface state" begin
    harness = JuliaForever5
    original = (; pending=(:first, :second), status="Streaming", streaming="partial", retained=42)
    queued = harness.finishprojection(original, :first, "Complete", "Queued")
    @test queued == (; pending=(:second,), status="Queued", streaming="", retained=42)
    @test original.pending == (:first, :second)
    @test original.streaming == "partial"
    @test harness.finishprojection(queued, :second, "Complete").status == "Complete"

    call = harness.ToolCall(:calculation, :julia, (; code="1 + 1"))
    session = harness.Session(:lifecycle, (harness.UserMessage("prompt"), harness.ToolRequests((call,))))
    snapshot = harness.terminalview(session; draft="unsent", usage="cached")
    row = only(keys(snapshot.cards))
    card, group = snapshot.cards[row].key, harness.groupkey(snapshot, row)
    snapshot.labels[card] = "Calculation"
    union!(snapshot.expanded, (card, group))
    snapshot.clocks[group] = (; run=:first, started=UInt64(1), stopped=nothing)
    snapshot = merge(snapshot, (; pending=[:first, :second], streaming="partial", compaction="Compacted", outbox=[:first => "prompt", :second => "queued"]))
    completed = harness.appendhistory(session, (harness.ToolsCompleted((harness.ToolResult(:calculation, 2),)), harness.FinalResponse("done")))
    finished = harness.present(snapshot, harness.Notice(:lifecycle, :first, :finished, completed, UInt64(20)), Val(:finished))
    @test finished.pending == [:second]
    @test finished.status == "Running"
    @test finished.streaming == ""
    @test finished.compaction === nothing
    @test finished.outbox == [:second => "queued"]
    @test finished.draft == "unsent"
    @test finished.usage == "cached"
    @test finished.labels[card] == "Calculation"
    @test card in finished.expanded && group in finished.expanded
    @test finished.clocks[group].stopped == UInt64(20)
    @test snapshot.pending == [:first, :second]
    @test snapshot.clocks[group].stopped === nothing
    failed = harness.present(finished, harness.Notice(:lifecycle, :second, :failed, "Failure detail", UInt64(30)), Val(:failed))
    @test isempty(failed.pending) && isempty(failed.outbox)
    @test failed.status == "Failure detail"
    single = merge(snapshot, (; pending=[:first]))
    @test harness.present(single, harness.Notice(:lifecycle, :first, :finished, completed), Val(:finished)).status == "Compacted"
    reasoning = harness.Notice(:lifecycle, :first, :delta, harness.StreamDelta(:reasoning, "ignored"))
    @test harness.present(snapshot, reasoning, Val(reasoning.kind)) === snapshot

    interface = harness.Web(identity)
    for id in (:first, :second)
        handle = (; session=:lifecycle, id, initial=session, input=harness.UserMessage("prompt"))
        harness.webrecord(interface, harness.Notice(:lifecycle, id, :started, handle))
    end
    @test interface.projections["lifecycle"].pending == ("first", "second")
    @test interface.projections["lifecycle"].run == "first"
    harness.webrecord(interface, harness.Notice(:lifecycle, :first, :delta, harness.StreamDelta(:text, "partial")))
    @test only(harness.websnapshot(interface).sessions).streaming == "partial"
    harness.webrecord(interface, harness.Notice(:lifecycle, :first, :finished, completed))
    browser = only(harness.websnapshot(interface).sessions)
    @test browser.status == "Queued"
    @test browser.pending == ("second",)
    @test browser.streaming == ""
    @test browser.title == "prompt"
    harness.webrecord(interface, harness.Notice(:lifecycle, :second, :failed, "Failure detail"))
    failedbrowser = only(harness.websnapshot(interface).sessions)
    @test failedbrowser.status == "Failed"
    @test isempty(failedbrowser.pending)
    @test failedbrowser.events == browser.events

    projected = (; run="first", status="Complete", pending=("first", "second"))
    for (status, pending, expected) in (
        ("Running", ("first",), "Complete"),
        ("Running", ("first", "second"), "Queued"),
        ("Stopping", ("first",), "Stopped"),
        ("Stopping", ("first", "second"), "Stopping"),
        ("Stopped", (), "Stopped"),
    )
        @test harness.webstatus(projected, (; run="first", status, pending)) == expected
    end
    @test harness.webstatus(projected, (; run="first", status="Running")) == "Queued"
    @test harness.webstatus(projected, (; run="second", status="Running", pending=())) == "Running"
    @test harness.webstatus(merge(projected, (; status="Failed")), (; run="first", status="Failed", pending=())) == "Failed"
    stream = merge(projected, (; streaming=IOBuffer()))
    write(stream.streaming, "partial")
    @test harness.webstreaming(stream, (; run="first", status="Stopping")) == "partial"
    @test position(stream.streaming) == ncodeunits("partial")
    @test harness.webstreaming(stream, (; run="second", status="Running")) == ""
end

@testset "Immutable core transformations" begin
    harness = JuliaForever5
    original = harness.Session(:original, (harness.UserMessage("first"),))
    changed = harness.appendhistory(original, (harness.FinalResponse("reply"),))
    child = harness.fork(changed, :child; select=history -> (first(history),))
    @test length(original.history) == 1
    @test length(changed.history) == 2
    @test child.id == :child
    @test child.history == original.history
    @test harness.nextactions(original) == (harness.Infer(),)
    @test isempty(harness.nextactions(changed))
    @test isempty(harness.nextactions(harness.Session(:empty)))
    previous = (model=(name="original", options=(temperature=0.5,)), tools=(:read,))
    patch = (model=(options=(temperature=0.1, limit=100),),)
    configured = harness.mergesettings(previous, patch)
    @test previous.model.options == (temperature=0.5,)
    @test configured.model == (name="original", options=(temperature=0.1, limit=100))
    @test configured.tools == previous.tools
    call = harness.ToolRequests((harness.ToolCall(:task, :julia, (; code="1")),))
    receipt = harness.ActionResult(:child, "done")
    output = harness.ToolsCompleted((harness.ToolResult(:task, 42),))
    history = (original.history..., call, receipt, output)
    @test harness.contexthistory(history) == (original.history..., call, output, receipt)
    compacted = harness.contexthistory((history..., harness.ContextChanged("summary")))
    @test length(compacted) == 1
    @test only(compacted).content == "summary"
    @test harness.toolvalue((output, harness.ToolsCompleted((harness.ToolResult(:task, 43),))), :task) == 43
    @test_throws KeyError harness.toolvalue(history, :absent)
    @test harness.compact(harness.Session(:empty), harness.MemoryJournal(), "") == ()
end

@testset "Atomic edits preserve original matching" begin
    harness = JuliaForever5
    @test harness.replacefiletext("a b c", ((oldText="a", newText="b"), (oldText="b", newText="a"))) == "b a c"
    @test harness.replacefiletext("aαβc", ((oldText="αβ", newText="γ"),)) == "aγc"
    @test harness.replacefiletext("abc", ()) == "abc"
    @test occursin("nonempty", harness.replacefiletext("abc", ((oldText="", newText="x"),)).error)
    @test occursin("did not match", harness.replacefiletext("abc", ((oldText="z", newText="x"),)).error)
    @test occursin("multiple times", harness.replacefiletext("aaaa", ((oldText="aa", newText="x"),)).error)
    @test occursin("overlap", harness.replacefiletext("abc", ((oldText="ab", newText="x"), (oldText="bc", newText="y"))).error)
    @test occursin("Edit 1", harness.replacefiletext("abc", ((oldText="z", newText="x"), (;))).error)
    mktempdir() do directory
        files = harness.FileTools(directory)
        path = joinpath(directory, "editable.txt")
        write(path, "alpha\nbeta\ngamma\n")
        chmod(path, 0o640)
        @test "editable.txt" in files(Val(:list))
        @test only(files(Val(:search); path="editable.txt", text="beta")) == (path="editable.txt", line=2, text="beta")
        failed = files(Val(:edit); path="editable.txt", edits=((oldText="absent", newText="changed"),))
        @test haskey(failed, :error)
        @test read(path, String) == "alpha\nbeta\ngamma\n"
        changed = files(Val(:edit); path="editable.txt", edits=((oldText="beta", newText="δ"), (oldText="alpha", newText="beta")))
        @test changed.edits == 2
        @test changed.path == realpath(path)
        @test read(path, String) == "beta\nδ\ngamma\n"
        @test filemode(path) & 0o777 == 0o640
        symlink(path, joinpath(directory, "linked.txt"))
        files(Val(:edit); path="linked.txt", edits=((oldText="gamma", newText="omega"),))
        @test islink(joinpath(directory, "linked.txt"))
        @test read(path, String) == "beta\nδ\nomega\n"
        write(joinpath(directory, "binary"), UInt8[0xff, 0x00])
        @test haskey(files(Val(:edit); path="binary", edits=()), :error)
        @test read(joinpath(directory, "binary")) == UInt8[0xff, 0x00]
    end
end

@testset "Bounded shell output and image previews" begin
    harness = JuliaForever5
    mktempdir() do directory
        shell = harness.ShellTools(directory)
        combined = shell((arguments=(command="printf out; printf err >&2",),))
        @test combined isa harness.ShellOutput
        @test success(combined)
        @test combined.text == "outerr"
        @test combined.path === nothing
        @test chomp(shell((arguments=(command="pwd",),)).text) == directory
        failed = shell((arguments=(command="exit 7", image="missing.png"),))
        @test failed.exitcode == 7
        @test occursin("code 7", failed.text)
        @test harness.toolstatus(failed, ToolCall(:shell, :shell, (;))) == (:tool_failed, (exitcode=7, signal=0))
        invalid = shell((arguments=(command="touch should-not-exist", timeout=-1),))
        @test haskey(invalid, :error)
        @test !isfile(joinpath(directory, "should-not-exist"))
        limited = shell((arguments=(command="printf '1\n2\n3\n4\n'",), shell_settings=harness.ShellSettings(max_lines=2, max_bytes=128)))
        try
            @test startswith(limited.text, "3\n4\n")
            @test occursin("Skipped", limited.text)
            @test read(limited.path, String) == "1\n2\n3\n4\n"
        finally
            rm(limited.path; force=true)
        end
        tail, skipped = harness.tail(IOBuffer("αβγ"), harness.ShellSettings(max_bytes=3))
        @test isvalid(tail)
        @test tail == "γ"
        @test skipped == 4
        timed = shell((arguments=(command="sleep 1", timeout=0.05),))
        @test timed.exitcode == 124
        @test occursin("Timed out", timed.text)
        pixels = read(`$(harness.magick()) -size 4x2 xc:red png:-`)
        write(joinpath(directory, "image.png"), pixels)
        preview = shell((arguments=(command="printf ready", image="image.png"),))
        @test preview isa harness.ShellImage
        @test preview.output.text == "ready"
        @test preview.image.data == pixels
        @test harness.contextvalue(preview, :image, 1) === preview
        @test first(harness.toolstatus(preview, ToolCall(:shell, :shell, (;)))) == :tool_finished
        absent = shell((arguments=(command="printf ready", image="missing.png"),))
        @test success(absent)
        @test occursin("Image not found", absent.text)
    end
end

@testset "File boundary behavior" begin
    harness = JuliaForever5
    mktempdir() do directory
        files = harness.FileTools(directory)
        write(joinpath(directory, "plain.txt"), "αβγ\nsecond\nthird")
        write(joinpath(directory, "trailing.txt"), "one\ntwo\n")
        write(joinpath(directory, "empty.txt"), "")
        write(joinpath(directory, "binary.bin"), UInt8[0x00, 0x01])
        write(joinpath(directory, "curly’s.txt"), "curly")
        @test files(Val(:read); path="plain.txt").text == "αβγ\nsecond\nthird"
        @test occursin("Continue with offset=2", files(Val(:read); path="plain.txt", limit=1).text)
        @test files(Val(:read); path="plain.txt", offset=3).text == "third"
        @test haskey(files(Val(:read); path="plain.txt", offset=4), :error)
        @test files(Val(:read); path="trailing.txt", offset=3).text == ""
        @test haskey(files(Val(:read); path="trailing.txt", offset=4), :error)
        @test files(Val(:read); path="empty.txt").text == ""
        @test haskey(files(Val(:read); path="empty.txt", offset=2), :error)
        @test occursin("offset=1", files(Val(:read); path="plain.txt", limit=0).text)
        @test files(Val(:read); path="empty.txt", limit=0).text == ""
        @test haskey(files(Val(:read); path="plain.txt", limit=-1), :error)
        @test haskey(files(Val(:read); path="binary.bin"), :error)
        @test files(Val(:read); path="@curly's.txt").text == "curly"
        settings = harness.ReadSettings(max_lines=1, max_bytes=4)
        @test occursin("exceeds 4 bytes", files(Val(:read); path="plain.txt", settings).text)
        @test harness.readpath(files, "absent.txt") == joinpath(directory, "absent.txt")
        @test harness.pageend(codeunits("a\nb\nc"), 1, 100) == (2, 1)
        @test harness.pageend(codeunits("a\nb\nc"), 10, 100) == (5, 2)
        @test harness.pageend(codeunits("a\nb\nc"), 10, 3) == (4, 2)
        @test harness.pageend(codeunits("abcdef"), 10, 3) == (0, 0)
        @test harness.imageextent(4, 8, "RightTop") == (8, 4, "RightTop")
        @test harness.imageextent(0, 8, "TopLeft") == ()
        @test harness.imageextent(nothing, 8, "TopLeft") == ()
        matches = NamedTuple[]
        @test harness.scan!(matches, directory, joinpath(directory, "plain.txt"), "absent") === matches
        @test harness.scan!(matches, directory, joinpath(directory, "plain.txt"), "second") === matches
        @test only(matches) == (path="plain.txt", line=2, text="second")
        pixels = read(`$(harness.magick()) -size 4x2 xc:red png:-`)
        write(joinpath(directory, "image.png"), pixels)
        original = files(Val(:read); path="image.png")
        @test original isa harness.ImagePage
        @test original.data == pixels
        @test occursin("4×2", original.note)
        resized = files(Val(:read); path="image.png", settings=harness.ReadSettings(image_width=2, image_height=2))
        @test harness.pngdimensions(resized.data) == (2, 1)
        @test occursin("Resized from 4×2", resized.note)
        @test haskey(files(Val(:read); path="image.png", settings=harness.ReadSettings(image_base64_bytes=4)), :error)
        write(joinpath(directory, "broken.png"), pixels[1:10])
        @test haskey(files(Val(:read); path="broken.png"), :error)
    end
end

@testset "Registry snapshots and concurrent updates" begin
    harness = JuliaForever5
    registry = harness.PluginRegistry((first=identity,))
    original = harness.pluginprofile(registry)
    @test harness.updateplugins!(registry, (;)) === original
    updated = harness.updateplugins!(registry, (; second=string))
    @test keys(original.plugins) == (:first,)
    @test updated.generation == original.generation + 1
    @test updated.plugins.second === string
    @test harness.pluginvalues(registry, (:second,)) == (second=string,)
    removed = harness.updateplugins!(registry; remove=(:first,))
    @test keys(removed.plugins) == (:second,)
    @sync for index in 1:16
        Threads.@spawn harness.updateplugins!(registry, (; Symbol("extension$index") => identity))
    end
    snapshot = harness.pluginprofile(registry)
    @test length(snapshot.plugins) == 17
    @test snapshot.generation == removed.generation + 16
    inbox = harness.ActionInbox()
    @sync for index in 1:32
        Threads.@spawn put!(inbox, harness.ActionResult(Symbol("result$index"), index))
    end
    @test !isempty(inbox)
    @test sort!([result.value for result in take!(inbox)]) == collect(1:32)
    @test isempty(inbox)
    @test take!(inbox) == ()
end

@testset "Run lifecycle and host commands" begin
    harness = JuliaForever5
    mktempdir() do directory
        journal = harness.MemoryJournal()
        provider = (request, emit) -> harness.FinalResponse("completed")
        plugins = merge(harness.baseplugins(; root=directory), (; provider, journal, authentication=Returns(()), logging=identity))
        agent = harness.AgentSpec(plugins, harness.defaultsettings())
        handle = harness.spawnrun(agent, harness.Session(:run), harness.UserMessage("prompt"))
        completed = fetch(handle)
        @test length(completed.history) == 2
        @test last(completed.history).content == "completed"
        @test fetch(handle.result).status == :complete
        @test harness.restore(journal(:load, :run)).history == completed.history
        @test harness.runiteration(()) === nothing
        @test harness.runiteration((completed, completed)) == (completed, completed)
        compacted = fetch(harness.spawnrun(agent, completed, harness.Compact("summary")))
        @test last(compacted.history) isa harness.ContextChanged
        @test length(compacted.history) == length(completed.history) + 1
        unchanged = fetch(harness.spawnrun(agent, harness.Session(:empty), harness.Compact("")))
        @test isempty(unchanged.history)
        cancelled = fetch(harness.spawnrun(agent, completed, harness.Compact("ignored"); control=(Threads.Atomic{Bool}(false),)))
        @test cancelled.history == completed.history
        disabled = harness.AgentSpec(merge(plugins, (compaction=Returns(()),)), agent.settings)
        @test fetch(harness.spawnrun(disabled, completed, harness.Compact("ignored"))).history == completed.history
        host = harness.Host(agent)
        @test harness.submit(host, :missing, "prompt") isa harness.InvalidCommand
        @test harness.dispatchcommand(host, nothing, Val(:new), "second").id == :second
        @test harness.dispatchcommand(host, nothing, Val(:new), "second") isa harness.InvalidCommand
        @test harness.dispatchcommand(host, nothing, Val(:switch), "missing") isa harness.InvalidCommand
        @test harness.dispatchcommand(host, nothing, Val(:switch), "main").id == :main
        @test harness.dispatchcommand(host, :second, Val(:switch), "second").id == :second
        @test harness.hoststate(host).active == :main
        @test harness.dispatchcommand(host, nothing, Val(:fork), "") isa harness.InvalidCommand
        @test harness.dispatchcommand(host, nothing, Val(:fork), "forked invalid") isa harness.InvalidCommand
        @test harness.dispatchcommand(host, nothing, Val(:fork), "forked -1") isa harness.InvalidCommand
        @test harness.dispatchcommand(host, nothing, Val(:fork), "forked 0").id == :forked
        @test harness.dispatchcommand(host, nothing, Val(:model), "") == "Usage: /model ID"
        @test harness.dispatchcommand(host, nothing, Val(:model), "bad model") == "Usage: /model ID"
        @test harness.dispatchcommand(host, nothing, Val(:model), "fixture") == "Model: fixture"
        @test harness.hoststate(host).agent.settings.model.model == "fixture"
        @test harness.dispatchcommand(host, nothing, Val(:fastmodel), "bad model") == "Usage: /fastmodel ID|off"
        @test harness.dispatchcommand(host, nothing, Val(:fastmodel), "off") == "Fast model disabled."
        @test startswith(harness.dispatchcommand(host, nothing, Val(:thinking), "invalid"), "Usage:")
        @test startswith(harness.dispatchcommand(host, nothing, Val(:fastthinking), "invalid"), "Usage:")
        @test harness.dispatchcommand(host, nothing, Val(:cancel), "") == "No active run."
        subscription = harness.subscribe(host)
        notice = harness.Notice(:main, :test, :example, "payload")
        @test harness.publishhost(host, notice) === notice
        @test take!(subscription) === notice
        @test harness.unsubscribe!(host, subscription) === subscription
        @test !isopen(subscription)
        @test isempty(harness.hoststate(host).observers)
        log = harness.RunLog(joinpath(directory, "events.jsonl"))
        @test log(notice) === notice
        @test length(readlines(log.path)) == 1
        filtered = harness.Notice(:main, :test, :delta, "token")
        @test log(filtered) === filtered
        @test length(readlines(log.path)) == 1
        commit = harness.Commit(:test, harness.Session(:saved), (harness.UserMessage("stored"),))
        @test journal(:append, commit) === commit
        disk = harness.Journal(joinpath(directory, "journal"))
        @test disk(:append, commit) === commit
        @test harness.restore(disk(:load, :saved)).history == harness.restore(commit).history
        account = harness.costaccount(journal)
        @test harness.charge!(journal, account, nothing) === account
        @test harness.charge!(journal, account, 1.5) === account
        @test harness.cost(account) == 1.5
        diskaccount = harness.costaccount(disk)
        @test harness.charge!(disk, diskaccount, 2.5) === diskaccount
        @test harness.cost(diskaccount) == 2.5
        restored = Ref{typeof(account)}()
        @test harness.restoreaccount!(restored, journal, commit, nothing) === restored[]
    end
end
