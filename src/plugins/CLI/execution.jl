const CLI_USAGE = """
jf exec [--json] [OPTIONS] [--] [PROMPT...]   Print the final answer or stream JSONL events. Omit PROMPT or use - for stdin.
jf rpc [OPTIONS]                              Read JSONL commands on stdin. Run jf rpc --help for the protocol.
jf delete terminal|web NAME                   Delete a chat and its unshared assets while JF is closed.
Options: --session ID (start or continue; otherwise fresh), --provider ID, --model ID, --thinking LEVEL.
Aliases for exec: -p, --print."""

function appcommand(::Val{:delete}, arguments::Tuple{AbstractString,AbstractString})
    interface, name = arguments
    namespace = (; terminal="", web="web")[Symbol(interface)]
    host = apphost(; namespace, repair=nothing)
    try
        state = hoststate(host)
        chat = only(session for session in conversations(state) if session.id === Symbol(name))
        delete!(state.agent.journal, state.agent.plugins.assets, chat)
    finally
        close(host)
    end
    0
end

appcommand(::Union{Val{Symbol("-p")},Val{Symbol("--print")}}, args) = appcommand(Val(:exec), args)

function appcommand(mode::Union{Val{:exec},Val{:rpc}}, args)
    words = Iterators.Stateful(args)
    session = Symbol(uuid4())
    env = copy(ENV)
    variables = Dict("--provider" => "JULIAFOREVER_PROTOCOL", "--model" => "JULIAFOREVER_MODEL", "--thinking" => "JULIAFOREVER_THINKING")
    while !isempty(words) && startswith(peek(words), "--") && peek(words) != "--"
        flag = popfirst!(words)
        if flag == "--session"
            session = Symbol(popfirst!(words))
        elseif flag == "--help"
            mode = Val(:help)
        elseif flag == "--json" && mode === Val(:exec)
            mode = Val(:json)
        else
            env[variables[flag]] = popfirst!(words)
        end
    end
    peek(words) == "--" && popfirst!(words)
    headless(mode, Tuple(words), session, env)
end

headless(::Val{:help}, ::Tuple{}, session, env) = appprint(join((CLI_USAGE, RPC_USAGE), "\n"))

function headless(mode, arguments, id, env)
    output = stdout
    # Pipe EOF closes the reader. Keep stdin intact for redirect_stdio to restore.
    open(Base.dup(RawFD(0))) do input
        redirect_stdio(; stdin=devnull, stdout=stderr) do
            host = clihost(id; env)
            hoststate(host).agent.plugins.cli(host, mode, arguments; input, output)
        end
    end
end

function clihost(id; options...)
    apphost(; session=id, namespace="cli", options...)
end

function execute!(rpc, mode::Union{Val{:exec},Val{:json}}, arguments, input, output)
    message = isempty(arguments) || arguments == ("-",) ? read(input, String) : join(arguments, ' ')
    handle = prompt!(rpc.host, message)
    result = fetch(handle.result)
    if mode === Val(:exec) && result.status === :complete
        println(output, result.response)
    elseif result.status === :failed
        println(stderr, result.error)
    end
    Int(result.status !== :complete)
end

function launchcli(host::Host, mode=Val(:rpc), arguments=(); input=stdin, output=stdout)
    rpc = RPC(host, Lockable(output))
    events = subscribe(host)
    task = Base.Experimental.@sync begin
        Threads.@spawn stream(rpc, events, mode)
        Threads.@spawn try
            status = execute!(rpc, mode, arguments, input, output)
            foreach(handle -> wait(handle.result), agents(hoststate(host)))
            status
        finally
            close(host)
        end
    end
    fetch(task)
end
