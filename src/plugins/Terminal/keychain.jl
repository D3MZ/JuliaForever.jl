mutable struct TerminalKeychain
    request::CredentialRequest
    action::String
    target::String
    step::Symbol
    input::Vector{Char}
    name::String
    account::String
    secret::Vector{Char}
    duration::Int
    visible::Bool
end

function TerminalKeychain(request)
    draft = request.draft
    duration = something(findfirst(==(draft.duration), CREDENTIAL_DURATIONS), 0)
    account = username(request.action) ? draft.username : ""
    TerminalKeychain(request, operation(request.action), destination(request.action), :review, Char[], draft.name, account, Char[], duration, false)
end

terminalkeychain(model) = get(terminalplugins(model.submit), :keychain, nothing)
function terminalrequests(model, session)
    keychain = terminalkeychain(model)
    pending(keychainavailable(keychain) ? keychain : nothing, session)
end

function closekeychain!(model)
    panel = model.credential
    if panel !== nothing
        for chars in (panel.input, panel.secret)
            fill!(chars, '\0')
        end
        if model.paste !== nothing
            fill!(take!(model.paste), 0x00)
            model.paste = nothing
        end
        model.credential = nothing
    end
    nothing
end

function openkeychain!(model, argument)
    keychain = terminalkeychain(model)
    if !keychainavailable(keychain)
        attach!(model, "macOS Keychain is unavailable.")
    elseif isempty(argument)
        requests = terminalrequests(model, model.selected)
        if isempty(requests)
            attach!(model, "No pending requests. Remove an entry with /keychain forget NAME.")
        else
            stopvoice!(model)
            model.credential = TerminalKeychain(first(requests))
            push!(model.keychainrequests, model.selected)
        end
    else
        words = split(argument; limit=2)
        if length(words) == 2 && first(words) == "forget" && formtext(last(words))
            session, name = model.selected, String(last(words))
            Threads.@spawn queue!(model, Notice(session, :keychain, :status, forget(keychain, name)))
        else
            attach!(model, "Usage: /keychain [forget NAME]")
        end
    end
    nothing
end

function receive!(model, notice, ::Val{:keychain})
    requests = terminalrequests(model, notice.session)
    isempty(requests) ? delete!(model.keychainrequests, notice.session) : push!(model.keychainrequests, notice.session)
    panel = model.credential
    if panel !== nothing && panel.request.session === notice.session && !any(request -> request.id == panel.request.id, requests)
        closekeychain!(model)
    end
    nothing
end

function approvekeychain!(model, panel, input)
    keychain = terminalkeychain(model)
    accepted = if keychainavailable(keychain)
        answer!(keychain, panel.request.session, panel.request.id, input)
    else
        wipe!(input)
        false
    end
    closekeychain!(model)
    accepted || attach!(model, "That keychain request is no longer pending.")
    nothing
end

const DURATION_LABELS = ("Use once", "Expires", "Forever")

function credentialpaste!(panel::TerminalKeychain, bytes)
    if panel.step in (:name, :account, :secret, :minutes)
        chars = String(copy(bytes))
        isvalid(chars) && append!(panel.input, filter(panel.step === :minutes ? isdigit : isprint, chars))
    end
    fill!(bytes, 0x00)
    nothing
end

function keychainkey!(model, panel::TerminalKeychain, event)
    if event.key === :escape || (event.key === :ctrl && event.char == 'c')
        closekeychain!(model)
    elseif panel.visible
        keychainkey!(model, panel, Val(panel.step), event)
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:review}, event)
    if event.key === :char && event.action === Tachikoma.key_press
        if event.char == 's'
            approvekeychain!(model, panel, CredentialInput(:saved, strip(panel.name)))
        elseif event.char == 'd'
            approvekeychain!(model, panel, CredentialInput(:deny))
        elseif event.char == 'e'
            field!(panel, :name, panel.name)
        elseif event.char == 'n'
            username(panel.request.action) ? field!(panel, :account, panel.account) : field!(panel, :secret)
        end
    end
    nothing
end

function field!(panel::TerminalKeychain, step, text="")
    fill!(panel.input, '\0')
    empty!(panel.input)
    append!(panel.input, text)
    panel.step = step
    nothing
end

enterfield(event) = event.key in (:enter, :kp_enter) && event.action === Tachikoma.key_press

function keychainkey!(model, panel, ::Val{:name}, event)
    if enterfield(event)
        panel.name = String(panel.input)
        field!(panel, :review)
    else
        credentialchar!(panel.input, event, isprint)
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:account}, event)
    if enterfield(event) && !isempty(panel.input)
        panel.account = String(panel.input)
        field!(panel, :secret)
    else
        credentialchar!(panel.input, event, isprint)
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:secret}, event)
    if enterfield(event) && !isempty(panel.input)
        append!(panel.secret, panel.input)
        field!(panel, :duration)
    else
        credentialchar!(panel.input, event, isprint)
    end
    nothing
end

function credentialchar!(chars, event, allowed)
    if event.key === :char && allowed(event.char)
        push!(chars, event.char)
    elseif event.key === :backspace && !isempty(chars)
        chars[end] = '\0'
        pop!(chars)
    elseif event.key === :ctrl && event.char == 'u'
        fill!(chars, '\0')
        empty!(chars)
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:duration}, event)
    if event.key in (:left, :right, :tab, :backtab)
        shift = event.key in (:left, :backtab) ? -1 : 1
        index = iszero(panel.duration) && shift == -1 ? length(DURATION_LABELS) : mod1(panel.duration + shift, length(DURATION_LABELS))
        panel.duration = index
    elseif enterfield(event) && !iszero(panel.duration)
        if CREDENTIAL_DURATIONS[panel.duration] == "expires"
            minutes = panel.request.draft.minutes
            field!(panel, :minutes, minutes === nothing ? "" : string(minutes))
        else
            savekeychain!(model, panel, nothing)
        end
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:minutes}, event)
    if enterfield(event)
        savekeychain!(model, panel, tryparse(Int, String(panel.input)))
    else
        credentialchar!(panel.input, event, isdigit)
    end
    nothing
end

function savekeychain!(model, panel, minutes)
    input = credentialinput(panel.name, panel.account, Vector{UInt8}(codeunits(String(panel.secret))), CREDENTIAL_DURATIONS[panel.duration], minutes)
    input === nothing || approvekeychain!(model, panel, input)
    nothing
end

keychainline(panel, ::Val{:review}) = (isempty(panel.name) ? "Name (optional)" : "Name  " * panel.name, "E Edit name   S Use saved   N Enter password   D Deny")
keychainline(panel, ::Val{:name}) = ("Name  " * String(panel.input) * "▏", "Enter Continue")
keychainline(panel, ::Val{:account}) = ("Username  " * String(panel.input) * "▏", "Enter Continue")
keychainline(panel, ::Val{:secret}) = ("Password / secret  " * keychainmask(panel.input), "Enter Choose duration")
keychainline(panel, ::Val{:duration}) = ("Duration  " * join((i == panel.duration ? "› $label" : "  $label" for (i, label) in enumerate(DURATION_LABELS)), "   "), "←/→ Choose   Enter Approve")
keychainline(panel, ::Val{:minutes}) = ("Expires in minutes  " * String(panel.input) * "▏", "Enter Approve")
keychainmask(chars) = isempty(chars) ? "▏" : "••••••••▏"

function drawkeychain!(frame, panel::TerminalKeychain)
    area = frame.area
    buffer = frame.buffer
    width = min(area.width, 76)
    if width > 6 && area.height > 4
        accent, muted = jfstyle(:user, isthemed(nothing)), jfstyle(:muted, isthemed(nothing))
        bright = Tachikoma.tstyle(:text; bold=true)
        label, keys = keychainline(panel, Val(panel.step))
        purpose = isempty(panel.request.purpose) ? "" : "\n\n" * Tachikoma.truncate_to_width(panel.request.purpose, width - 6)
        spans = [Tachikoma.Span(panel.action * "\n", accent), Tachikoma.Span(panel.target, bright), Tachikoma.Span(purpose * "\n\n", muted),
            Tachikoma.Span(label * "\n", Tachikoma.tstyle(:text)), Tachikoma.Span(keys * "   Esc Close", muted)]
        paragraph = Tachikoma.Paragraph(spans; wrap=Tachikoma.char_wrap, show_scrollbar=false)
        rows = Tachikoma.paragraph_line_count(paragraph, width - 6)
        body = Tachikoma.center(area, width, min(area.height, max(14, rows + 4)))
        header = Tachikoma.Block(title=" Keychain ", border_style=accent)
        slot = Tachikoma.margin(Tachikoma.inner_area(header, body); left=2, right=2, top=1)
        panel.visible = rows <= slot.height
        message = panel.visible ? paragraph : Tachikoma.Paragraph("Resize to review this destination. Esc Close"; style=muted, wrap=Tachikoma.word_wrap)
        Tachikoma.render(header, body, buffer)
        Tachikoma.render(message, slot, buffer)
    else
        panel.visible = false
    end
    nothing
end
