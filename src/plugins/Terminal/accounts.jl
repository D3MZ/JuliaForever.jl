struct SignIn
    login::Login
    page::LoginPage
    visible::Vector{LoginItem}
    field::TextInput
    apply::Button
end

const LoginPicker = ChoicePicker{SignIn,LoginItem}
function LoginPicker(login, page)
    kind = SignIn(login, page, LoginItem[], TextInput(; label=page.label * "  "), Button("Continue"))
    picker = ChoicePicker(kind, page.items)
    for index in eachindex(page.items)
        page.items[index].checked && set_value!(picker.list, index)
    end
    isempty(page.label) || (picker.input.label = kind.field.label)
    picker
end

caption(kind::SignIn) = kind.page.title
emptychoices(kind::SignIn) = isempty(kind.page.items) ? "No saved accounts" : "No matching choices"
choicewidth(items::Vector{LoginItem}) = maximum(item -> textwidth(item.name), items; init=0) + maximum(item -> textwidth(item.description), items; init=0) + 10
function choices(kind::SignIn, source, query)
    words = split(lowercase(query))
    empty!(kind.visible)
    append!(kind.visible, (item for item in source if all(word -> occursin(word, lowercase("$(item.name) $(item.description) $(item.value)")), words)))
    if kind.page.kind === :models && isempty(kind.visible) && ismodelid(query)
        push!(kind.visible, LoginItem("Use $query", query))
    end
    width = maximum(item -> textwidth(item.name), source; init=0)
    [ListItem(isempty(item.description) ? item.name : rpad(item.name, width + 3) * item.description, RESET; prefix=item.checked ? "✓ " : "  ") for item in kind.visible]
end

function signin!(model, action, argument="")
    login = Login(agenthost(model.submit), action, argument)
    waitlogin!(model, login)
end

function waitlogin!(model, login)
    picker!(model, LoginPicker(login, LoginPage(; kind=:waiting, title="Connecting…")))
    session = model.selected
    watch = Threads.@spawn for page in login.pages
        queue!(model, Notice(session, :login, :login, (login.id, page)))
    end
    errormonitor(watch)
    model
end

receive!(model, notice, ::Val{:provider}) = empty!(model.catalogues)
function receive!(model, notice, ::Val{:login})
    id, page = notice.value
    picker = model.picker
    if picker isa LoginPicker && picker.kind.login.id == id
        if page.kind === :done
            picker!(model, nothing)
            empty!(model.catalogues)
            isempty(page.title) || attach!(model, page.title)
        else
            picker!(model, LoginPicker(picker.kind.login, page))
        end
    end
    model
end

function back!(model, picker::LoginPicker)
    close(picker.kind.login)
    picker!(model, nothing)
end

editor(picker::LoginPicker) = picker.kind.page.kind in (:options, :models) ? picker : picker.kind.field

function apply!(model, picker::LoginPicker)
    (; login, page, field, visible) = picker.kind
    if page.kind === :device || page.kind === :browser && isempty(field.buffer)
        activate!(model, page.url)
    else
        reply = editor(picker) === picker ? (isempty(visible) ? "" : visible[value(picker.list)].value) : text(field)
        if !isempty(strip(reply)) && page.kind !== :waiting
            page.kind === :browser ? redirect!(login, reply) : put!(login, reply)
            clear!(field)
            picker!(model, LoginPicker(login, LoginPage(; kind=:waiting, title="Connecting…")))
        end
    end
end

function dispatchkey!(model, picker::LoginPicker, event)
    page = picker.kind.page
    if event.key === :ctrl && event.char == 'o' && !isempty(page.url)
        activate!(model, page.url)
    elseif event.key === :ctrl && event.char == 'y' && !isempty(page.url)
        clipboard_copy!(model.terminal, isempty(page.code) ? page.url : page.code)
    else
        pickerkey!(model, picker, event)
    end
    model
end

function click!(model, picker::LoginPicker, field::TextInput, event)
    url = link(model.terminal, event)
    if url !== nothing && event.button === mouse_left && event.action === mouse_release
        activate!(model, url)
    elseif handle_mouse!(picker.kind.apply, event)
        apply!(model, picker)
    else
        handle_mouse!(field, event)
    end
end

function drawsurface(model, frame, decoration, picker::LoginPicker)
    (; page, field, apply) = picker.kind
    area, buffer = frame.area, frame.buffer
    if page.kind in (:options, :models)
        drawchoice!(picker, area, buffer)
    elseif page.kind === :waiting
        inner = preferencepanel(buffer, area, page.title, textwidth("Esc Cancel"), 1)
        preferenceline!(buffer, inner, "Esc Cancel", tstyle(:text_dim))
    else
        browser = page.kind === :browser
        device = page.kind === :device
        link = !isempty(page.url)
        hint = device ? "Enter Open   Ctrl+Y Copy code   Esc Cancel" : browser ? "Enter Open   Ctrl+Y Copy link   Esc Cancel" : link ? "Ctrl+O Get key   Esc Cancel" : "Esc Cancel"
        button = browser || device ? nothing : apply
        width = textwidth("Enter Continue   Ctrl+O Open link   Esc Cancel") + intrinsic_size(apply)[1]
        inner = preferencepanel(buffer, area, page.title, width, 3 + 2 * (link + !isempty(page.detail) + browser))
        top = inner.y
        if link
            label = browser || device ? "Open sign-in page ↗" : "Get API key ↗"
            style = Style(; fg=theme().primary, hyperlink=page.url, underline=true)
            preferenceline!(buffer, Rect(inner.x, top, inner.width, 1), label, style)
            top += 2
        end
        if !isempty(page.detail)
            render(Paragraph(page.detail; style=tstyle(:text), wrap=word_wrap), Rect(inner.x, top, inner.width, 2), buffer)
            top += 2
        end
        if device
            preferenceline!(buffer, Rect(inner.x, top, inner.width, 1), page.code, tstyle(:accent; bold=true))
        else
            browser && preferenceline!(buffer, Rect(inner.x, top, inner.width, 1), "On another device? Paste the final URL.", tstyle(:text_dim))
            display = picker.input
            resize!(display.buffer, length(field.buffer))
            page.kind === :text ? copyto!(display.buffer, field.buffer) : fill!(display.buffer, '•')
            display.cursor = field.cursor
            draw!(display, Rect(inner.x, top + browser, inner.width, 1), buffer)
            field.last_area = display.last_area
        end
        preferencefooter!(buffer, anchor(inner, inner.width, 1; v=:bottom), hint, button)
    end
end
