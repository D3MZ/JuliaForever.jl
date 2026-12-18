const WEB_CLIENT = ScopedValues.ScopedValue("")
webclient(id) = isempty(id) ? "" : "web:$(UUID(id))"

function webcontrols(interface, signals)
    if haskey(interface.targeted, :host)
        host = interface.targeted.host
        client = WEB_CLIENT[]
        navigation = [event.destination for event in signals if event.kind == "navigate" && !isempty(client) && event.client == client]
        lock(host.state) do value
            requests = screens(value[], client)
            captures = [id for (id, item) in requests if isempty(item.command)]
            notebooks = [(; id, session=string(owner(value[], item.chat)), value=item.command) for (id, item) in requests if !isempty(item.command)]
            (; screens=captures, notebooks, navigation)
        end
    else
        (;)
    end
end

function respond(interface, ::Val{:GET}, ::Val{:models}, request, path)
    agent = hoststate(interface.targeted.host).agent
    slot = get(path, 2, "") == "fast" ? :fast : :model
    needslogin(agent) ? webjson(200, (; login=true)) : webmodels(agent, slot)
end

function webmodels(agent, slot)
    selection = modelselection(agent.settings, slot)
    catalogue = modelcatalogue(agent)
    entry = modelentry(catalogue, selection.current)
    provider = providerlabel(Val(agent.settings.model.protocol))
    webjson(200, (; provider, ids=modellist(selection, catalogue), selection.current, entry.efforts, entry.default,
        modelslot(agent.settings, Val(slot)).thinking))
end

function respond(interface, ::Val{:GET}, ::Val{:skills}, request, path)
    webjson(200, skillchoices(hoststate(interface.targeted.host).agent.settings.skills))
end

function respond(interface, ::Val{:GET}, ::Val{:agents}, request, path)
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
    host = interface.targeted.host
    plugins = pluginprofile(host.registry).plugins
    jobs = agenda(get(plugins, :automations, nothing))
    saved = collect(values(connections(get(plugins, :keychain, nothing))))
    access = interface.service(:access)
    pairing = lock(invite -> invite.published, access.invitation)
    webjson(200, (; jobs, saved, devices=devices(access), pairing))
end

function respond(interface, ::Val{:POST}, ::Val{:screen}, request, path)
    key = (WEB_CLIENT[], UUID(path[2]))
    lock(interface.targeted.host.state) do value
        put!(value[].screens[key], String(request.body))
    end
    webjson(200, (; received=true))
end

function respond(interface, ::Val{:POST}, ::Val{:invitation}, request, path)
    access = interface.service(:access)
    link = weblink(issue!(access))
    webjson(200, (; url=link === nothing ? nothing : link.url))
end

function guestname(members, label, settings)
    name = isempty(label) ? string(rand(split(settings.guest_adjectives)), '-', rand(split(settings.guest_animals))) : label
    used = Set(lowercase(guest.name) for guest in values(members))
    push!(used, "host")
    names = (i == 1 ? name : "$name-$i" for i in Iterators.countfrom(1))
    first(candidate for candidate in names if lowercase(candidate) ∉ used)
end

function guests!(interface, access, invite, ::Val{:invite}, request)
    if !invite.published
        (; available=false)
    else
        name = guestname(access.guests, strip(String(request.body)), interface.settings)
        ticket = websecret()
        expires = epoch() + access.validity
        access.guests[bytes2hex(sha256(ticket))] = Guest(websessionid(request), name, 0, expires)
        (; available=true, name, url="$(invite.origin)/#access=$ticket", expires=instant(expires))
    end
end

function guests!(interface, access, invite, ::Val{:drop}, request)
    name = lowercase(strip(String(request.body)))
    before = length(access.guests)
    filter!(pair -> lowercase(last(pair).name) != name, access.guests)
    (; dropped=length(access.guests) != before)
end

function guests!(interface, access, invite, ::Val{:list}, request)
    [(; guest.name, joined=instant(guest.joined)) for guest in values(access.guests) if guest.joined > 0]
end

function respond(interface, ::Val{:POST}, ::Val{:guests}, request, path)
    access = interface.service(:access)
    action = Val(Symbol(path[2]))
    result = lock(access.invitation) do invite
        now = epoch()
        filter!(pair -> last(pair).expires > now, access.guests)
        guests!(interface, access, invite, action, request)
    end
    if action === Val(:drop) && result.dropped
        lock(() -> notify(interface.condition; all=true), interface.condition)
    end
    webjson(200, result)
end
