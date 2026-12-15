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
