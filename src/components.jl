struct Service{Role,F}
    call::F
end

Service{Role}(call) where Role = Service{Role,typeof(call)}(call)
(service::Service)(arguments...) = service.call(arguments...)

const Provider = Service{:provider}
const Tools = Service{:tools}
const Request = Service{:request}
const Policy = Service{:policy}
const Journal = Service{:journal}
const Observer = Service{:observer}
const Interpreter = Service{:interpreter}
const Committer = Service{:committer}

execute(provider, tools, request, session::Session, ::Infer) = provider(request(session))::Event
execute(provider, tools, request, session::Session, action::ExecuteTools) = ToolsCompleted(map(call -> ToolResult(call.id, tools(call)), action.calls))

function components(; provider, tools, journal, observer=Returns(nothing), request=session -> session.history, policy=nextactions, scope=())
    contracts = (; provider=Provider, tools=Tools, journal=Journal, observer=Observer, request=Request, policy=Policy)
    callbacks = (; provider, tools, journal, observer, request, policy)
    leaves = Tuple(Component(name; scope, provides=(contract,)) do
        contract(callbacks[name]), Returns(nothing)
    end for (name, contract) in pairs(contracts))

    interpreter = Component(:interpreter; scope, provides=(Interpreter,), requires=(Provider, Tools, Request)) do provider, tools, request
        Interpreter((session, actions) -> map(action -> execute(provider, tools, request, session, action), actions)), Returns(nothing)
    end

    committer = Component(:committer; scope, provides=(Committer,), requires=(Journal, Observer)) do journal, observer
        Committer(commit -> (journal(commit); observer(commit))), Returns(nothing)
    end

    agent = Component(:agent; scope, provides=(AgentSpec,), requires=(Policy, Interpreter, Committer)) do policy, interpreter, committer
        AgentSpec(policy, interpreter, committer), Returns(nothing)
    end

    (leaves..., interpreter, committer, agent)
end
