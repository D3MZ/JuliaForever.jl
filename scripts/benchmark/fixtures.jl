using JuliaForever, TOML, UUIDs
const J = JuliaForever

function populate!(journal, chat, count, bytes)
    session = Session(chat)
    for i in 1:count
        id = Symbol(uuid4())
        value = ntuple(identity, i)
        call = ToolCall(:sample, :julia, (; code="ntuple(identity, $i)"))
        preview = J.Output(write(journal.objects, value), value)
        result = ToolResult(call.id, preview)
        answer = FinalResponse("Restored $i" * repeat("x", bytes))
        batch = (UserMessage("Sample $i"), ToolRequests((call,)), ToolsCompleted((result,)), answer)
        journal(:append, Commit(id, Session(id), batch))
        link = Commit(id, session, (J.MessageRef(id),))
        journal(:append, link)
        session = restore(link)
    end
end

function fixtures(root, data)
    policy = TOML.parsefile(joinpath(@__DIR__, "usability.toml"))
    count = policy["active_turns"]
    for name in ("empty", "restored", "archive")
        env = Dict("XDG_DATA_HOME" => joinpath(data, name))
        journal = Journal(J.projectstorage(root, env))
        if name != "empty"
            J.registerchat!(J.Desk(journal), :archive, J.ChatSettings(""))
            populate!(journal, :main, count, 0)
        end
        if name == "archive"
            populate!(journal, :archive, count, cld(policy["inactive_mib"] * 2^20, count))
        end
    end
end

fixtures(ARGS...)
