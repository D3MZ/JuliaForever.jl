@testset "Usage and recorded costs preserve mixed histories" begin
    history = (UserMessage("prompt"), FinalResponse("reply"; usage=(input=5, output=3, cached=2, reasoning=0)),
        ToolRequests((); usage=(input=7, output=2, cached=1, reasoning=4)))
    totals = usage((; history, prices=(input=1.0, cached=0.1, output=2.0)))
    @test (totals.input, totals.output, totals.cached, totals.reasoning) == (12, 5, 3, 4)
    @test totals.cost ≈ 19.3 / 1_000_000
    @test usage((; history=(), prices=nothing)).cost === nothing
    @test JF.recordedcost(nothing, ()) === nothing
    paid = FinalResponse("paid"; native=(; usd=0.25))
    unknown = FinalResponse("unknown"; native=(; protocol=:chatgpt, blocks=((usage=(cost=(total="unknown",),),),)))
    @test JF.recordedcost(nothing, (paid, unknown, UserMessage("unbilled"))) == 0.25
end

@testset "Concurrent accounting and journal replay" begin
    for journal in (MemoryJournal(), Journal(mktempdir()))
        parent = JF.costaccount(journal)
        accounts = [JF.branch(parent) for _ in 1:24]
        ready, start = Channel{Nothing}(length(accounts)), Channel{Nothing}(length(accounts))
        tasks = map(enumerate(accounts)) do (index, account)
            Threads.@spawn begin
                put!(ready, nothing)
                take!(start)
                JF.charge!(journal, account, 0.25)
                session = Session(Symbol("storage-$index"))
                JF.savecheckpoint(journal, Commit(:run, session, (UserMessage(string(index)),)), account)
            end
        end
        foreach(_ -> take!(ready), accounts)
        foreach(_ -> put!(start, nothing), accounts)
        foreach(fetch, tasks)
        @test JF.cost(parent) == 6.0
        @test all(account -> JF.cost(account) == 0.25, accounts)
        @test length(journal(:list, nothing)) == length(accounts)
        @test all(index -> only(restore(journal(:load, Symbol("storage-$index"))).history).content == string(index), eachindex(accounts))
        restored = journal isa Journal ? Journal(journal.directory) : journal
        record = JF.journalcheckpoint(restored, Symbol("storage-1"))
        reference = Ref{JF.CostAccount{JF.USD}}()
        JF.restoreaccount!(reference, restored, record, nothing)
        @test JF.cost(reference[]) == 0.25
        @test JF.cost(JF.costaccount(restored, parent.path)) == 6.0
    end
end

@testset "Concurrent appends preserve serialized records" begin
    mktempdir() do directory
        journal = Journal(directory)
        tasks = [Threads.@spawn journal(:append, Commit(:run, Session(:shared), (UserMessage(string(index)),))) for index in 1:40]
        foreach(fetch, tasks)
        records = open(stream -> collect(JF.journalentries(stream)), JF.journalpath(journal, :shared))
        @test sort(parse.(Int, [only(record.events).content for record in records])) == 1:40
        @test only(journal(:load, :shared).events).content == only(last(records).events).content
    end
end

@testset "Code workspaces own evaluation and preserve caller scope" begin
    code = CodeMode()
    invoke(session, text) = code((; session=Session(session), arguments=(; code=text)))
    @test invoke(:serial, "counter = 0") == "0"
    tasks = [Threads.@spawn invoke(:serial, "previous = counter; yield(); counter = previous + 1") for _ in 1:30]
    foreach(fetch, tasks)
    @test invoke(:serial, "counter") == "30"
    @test_throws ErrorException invoke(:serial, "error(\"cell failed\")")
    @test invoke(:serial, "counter + 1") == "31"

    scoped = Base.ScopedValues.ScopedValue(0)
    ready, release = Channel{Nothing}(1), Channel{Nothing}(1)
    JF.withworkspace(code, :blocked) do workspace
        Core.eval(workspace, :(const ready = $ready))
        Core.eval(workspace, :(const release = $release))
        Core.eval(workspace, :(const context = $scoped))
    end
    blocked = Threads.@spawn Base.ScopedValues.with(scoped => 17) do
        invoke(:blocked, "put!(ready, nothing); take!(release); context[]")
    end
    take!(ready)
    parallel = Threads.@spawn invoke(:independent, "6 * 7")
    try
        @test timedwait(() -> istaskdone(parallel), 10) === :ok
    finally
        put!(release, nothing)
    end
    @test fetch(parallel) == "42"
    @test fetch(blocked) == "17"
end

@testset "Concurrent log writes and warning state" begin
    mktempdir() do directory
        path = joinpath(directory, "events.jsonl")
        logging = JF.RunLog(path)
        tasks = [Threads.@spawn logging(Notice(:main, Symbol("run-$index"), :started, nothing)) for index in 1:30]
        foreach(fetch, tasks)
        records = JF.JSON.parse.(readlines(path))
        @test length(records) == 30
        @test Set(record["run"] for record in records) == Set("run-$index" for index in 1:30)
        @test stat(path).mode & 0o777 == 0o600
        logging = JF.RunLog(joinpath(directory, "missing", "events.jsonl"))
        @test_logs (:warn, "Could not write Julia Forever diagnostics") begin
            logging(Notice(:main, :one, :started, nothing))
            logging(Notice(:main, :two, :started, nothing))
        end
    end
end

@testset "OAuth callback accepts one concurrent result" begin
    callback = JF.chatgptcallback("expected")
    @test callback.handler(JF.HTTP.Request("GET", "/auth/callback?state=wrong&code=ignored&client_id=client")).status == 400
    @test !isready(callback.result)
    tasks = [Threads.@spawn callback.handler(JF.HTTP.Request("GET", "/auth/callback?state=expected&code=code-$index&client_id=client")) for index in 1:20]
    statuses = [fetch(task).status for task in tasks]
    @test count(==(200), statuses) == 1
    @test count(==(409), statuses) == 19
    @test fetch(callback.result).code == "code-$(findfirst(==(200), statuses))"
    @test callback.handler(JF.HTTP.Request("GET", "/auth/callback?state=expected&code=late&client_id=client")).status == 409

    denied = JF.chatgptcallback("denied")
    @test denied.handler(JF.HTTP.Request("GET", "/auth/callback?state=denied&error=cancelled")).status == 400
    @test fetch(denied.result) === nothing
    @test denied.handler(JF.HTTP.Request("GET", "/auth/callback?state=denied&code=late&client_id=client")).status == 409
end
