const WEB_CLIENT = ScopedValues.ScopedValue("")
webclient(id) = tryparse(UUID, id) === nothing ? "" : "web:$id"

function webcontrols(interface, selected, offset, cursor)
    if haskey(interface.targeted, :host)
        host = interface.targeted.host
        client = WEB_CLIENT[]
        navigation = lock(interface.condition) do
            [event.destination for event in @view(interface.feed[offset+1:cursor]) if event.kind == "navigate" && !isempty(client) && event.client == client]
        end
        lock(host.state) do value
            desk = value[].desk
            screens = [item.id for item in desk.pending if item.kind == :screen && item.client == client]
            (; screens, navigation, questions=decisionview.(questions(desk)), chatsettings(desk, selected).policy)
        end
    else
        (;)
    end
end

function respond(interface, ::Val{:GET}, ::Val{:models}, request, path)
    haskey(interface.targeted, :host) || return webmissing()
    agent = hoststate(interface.targeted.host).agent
    slot = get(path, 2, "") == "fast" ? :fast : :model
    selection = modelselection(agent.settings, slot)
    catalogue = modelcatalogue(agent)
    entry = modelentry(catalogue, selection.current)
    provider = providerlabel(Val(agent.settings.model.protocol))
    webjson(200, (; provider, ids=modellist(selection, catalogue), selection.current, entry.efforts, entry.default,
        modelslot(agent.settings, Val(slot)).thinking, catalogue.message))
end

function respond(interface, ::Val{:GET}, ::Val{:skills}, request, path)
    haskey(interface.targeted, :host) || return webmissing()
    webjson(200, skillchoices(hoststate(interface.targeted.host).agent.settings.skills))
end

function respond(interface, ::Val{:GET}, ::Val{:agents}, request, path)
    haskey(interface.targeted, :host) || return webmissing()
    state = hoststate(interface.targeted.host)
    items = map(agents(state)) do run
        value = string(owner(state, run.session))
        label = agentlabel(state, run)
        name = startswith(value, "session-") ? chopprefix(label, "$value · ") : label
        (; name, description=runcaption(runstate(run), runseconds(run)), value)
    end
    webjson(200, items)
end

function respond(interface, ::Val{:GET}, ::Val{:controls}, request, path)
    haskey(interface.targeted, :host) || return webmissing()
    host = interface.targeted.host
    plugins = pluginprofile(host.registry).plugins
    jobs = agenda(get(plugins, :automations, nothing))
    saved = collect(values(connections(get(plugins, :keychain, nothing))))
    access = interface.service(:access)
    webjson(200, (; jobs, saved, devices=devices(access), policies=POLICIES))
end

function respond(interface, ::Val{:POST}, ::Val{:screen}, request, path)
    client = WEB_CLIENT[]
    if isempty(client) || !haskey(interface.targeted, :host)
        failure(400, "Missing display identifier.")
    else
        answer = answer!(interface.targeted.host, get(path, 2, ""), String(request.body); client)
        answer isa InvalidCommand ? failure(409, answer.message) : webjson(200, (; received=true))
    end
end

function respond(interface, ::Val{:POST}, ::Val{:invitation}, request, path)
    access = interface.service(:access)
    access isa WebAccess || return webmissing()
    link = weblink(issue!(access))
    link === nothing ? failure(409, "No HTTPS origin connected.") : webjson(200, (; link.url))
end
