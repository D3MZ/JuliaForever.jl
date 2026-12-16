function respond(interface, ::Val{:POST}, ::Val{:login}, request, path)
    client = WEB_CLIENT[]
    step = path[2]
    body = String(request.body)
    if step in ("login", "logout")
        login = Login(interface.targeted.host, Val(Symbol(step)), body)
        lock(interface.logins) do logins
            filter!(pair -> isopen(last(pair)), logins)
            logins[(client, login.id)] = login
        end
        loginpage(login)
    else
        key = (client, UUID(path[3]))
        login = lock(logins -> logins[key], interface.logins)
        advance!(login, Val(Symbol(step)), body)
    end
end

loginpage(login) = webjson(200, (; login.id, page=take!(login)))
advance!(login::Login, ::Val{:wait}, body) = loginpage(login)
function advance!(login::Login, ::Val{:answer}, body)
    put!(login, body)
    loginpage(login)
end
function advance!(login::Login, ::Val{:redirect}, body)
    redirect!(login, body)
    webjson(200, (; login.id))
end
function advance!(login::Login, ::Val{:cancel}, body)
    close(login)
    webjson(200, (; login.id))
end
