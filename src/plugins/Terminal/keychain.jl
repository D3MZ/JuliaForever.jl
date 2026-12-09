mutable struct TerminalKeychain
    request::CredentialRequest
    action::String
    target::String
    step::Symbol
    input::Vector{Char}
    account::Vector{Char}
    secret::Vector{Char}
    lifetime::Int
    visible::Bool
end

TerminalKeychain(request) = TerminalKeychain(request, operation(request.action), destination(request.action), :review, Char[], Char[], Char[], 1, false)

terminalkeychain(model) = get(terminalplugins(model.submit), :keychain, nothing)
function terminalrequests(model, session)
    keychain = terminalkeychain(model)
    pending(keychainavailable(keychain) ? keychain : nothing, session)
end

function closekeychain!(model)
    panel = model.credential
    if panel !== nothing
        for chars in (panel.input, panel.account, panel.secret)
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
            attach!(model, "No pending requests. Remove an entry with /keychain forget LABEL.")
        else
            stopvoice!(model)
            model.credential = TerminalKeychain(first(requests))
            push!(model.keychainrequests, model.selected)
        end
    else
        words = split(argument)
        if length(words) == 2 && first(words) == "forget" && credentialname(last(words))
            session, name = model.selected, String(last(words))
            Threads.@spawn queue!(model, Notice(session, :keychain, :status, forget(keychain, name)))
        else
            attach!(model, "Usage: /keychain [forget LABEL]")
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

const CREDENTIAL_LIFETIMES = ("once", "expires", "forever")
const CREDENTIAL_LABELS = ("Once (not saved)", "Expires", "Forever")

function credentialpaste!(panel::TerminalKeychain, bytes)
    if panel.step in (:account, :secret, :minutes)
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
        event.char == 's' && approvekeychain!(model, panel, CredentialInput(:saved))
        event.char == 'd' && approvekeychain!(model, panel, CredentialInput(:deny))
        event.char == 'n' && (panel.step = username(panel.request.action) ? :account : :secret)
    end
    nothing
end

function moveinput!(target, panel)
    append!(target, panel.input)
    fill!(panel.input, '\0')
    empty!(panel.input)
    nothing
end

function keychainkey!(model, panel, ::Val{:account}, event)
    if event.key in (:enter, :kp_enter) && !isempty(panel.input)
        moveinput!(panel.account, panel)
        panel.step = :secret
    else
        credentialchar!(panel.input, event, isprint)
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:secret}, event)
    if event.key in (:enter, :kp_enter) && !isempty(panel.input)
        moveinput!(panel.secret, panel)
        panel.step = :lifetime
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
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:lifetime}, event)
    if event.key in (:left, :right, :tab, :backtab)
        shift = event.key in (:left, :backtab) ? -1 : 1
        panel.lifetime = mod1(panel.lifetime + shift, length(CREDENTIAL_LIFETIMES))
    elseif event.key in (:enter, :kp_enter) && event.action === Tachikoma.key_press
        if CREDENTIAL_LIFETIMES[panel.lifetime] == "expires"
            panel.step = :minutes
        else
            savekeychain!(model, panel, nothing)
        end
    end
    nothing
end

function keychainkey!(model, panel, ::Val{:minutes}, event)
    if event.key in (:enter, :kp_enter) && event.action === Tachikoma.key_press
        savekeychain!(model, panel, tryparse(Int, String(panel.input)))
    else
        credentialchar!(panel.input, event, isdigit)
    end
    nothing
end

function savekeychain!(model, panel, minutes)
    input = credentialinput(String(panel.account), Vector{UInt8}(codeunits(String(panel.secret))), CREDENTIAL_LIFETIMES[panel.lifetime], minutes)
    input === nothing || approvekeychain!(model, panel, input)
    nothing
end

keychainline(panel, ::Val{:review}) = ("Review the destination before approving.", "S Use saved   N Enter secret   D Deny")
keychainline(panel, ::Val{:account}) = ("Username  " * keychainmask(panel.input), "Enter Continue")
keychainline(panel, ::Val{:secret}) = ("Secret  " * keychainmask(panel.input), "Enter Choose lifetime")
keychainline(panel, ::Val{:lifetime}) = (join((i == panel.lifetime ? "› $label" : "  $label" for (i, label) in enumerate(CREDENTIAL_LABELS)), "   "), "←/→ Choose   Enter Approve")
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
        spans = [Tachikoma.Span(panel.request.name * "\n", bright), Tachikoma.Span(panel.action * "\n", accent), Tachikoma.Span(panel.target, bright),
            Tachikoma.Span("\n\n" * Tachikoma.truncate_to_width(panel.request.purpose, width - 6) * "\n\n", muted),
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
