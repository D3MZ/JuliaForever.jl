const KEYCOMMANDS = (
    (:enter, '\0') => :submit, (:shift_enter, '\0') => :newline, (:ctrl, 'j') => :newline,
    (:escape, '\0') => :cancel, (:ctrl_c, '\0') => :clear, (:ctrl, 'd') => :exit,
    (:tab, '\0') => :complete, (:backtab, '\0') => :thinking,
    (:alt_pageup, '\0') => :previous, (:alt_pagedown, '\0') => :next,
    (:up, '\0') => :history, (:down, '\0') => :history,
    (:pageup, '\0') => :scroll, (:pagedown, '\0') => :scroll,
    (:ctrl_home, '\0') => :top, (:ctrl_end, '\0') => :bottom,
    (:ctrl, 'l') => :model, (:ctrl, 'o') => :tool_details, (:ctrl, 'x') => :copy, (:f1, '\0') => :hotkeys,
    (:f2, '\0') => :mouse,
    (:ctrl, 'b') => :left, (:ctrl, 'f') => :right,
    (:home, '\0') => :line_start, (:ctrl, 'a') => :line_start,
    (:end_key, '\0') => :line_end, (:ctrl, 'e') => :line_end,
    (:alt, 'b') => :word_left, (:alt, 'f') => :word_right,
    (:alt_backspace, '\0') => :delete_word_left, (:ctrl, 'w') => :delete_word_left,
    (:alt_delete, '\0') => :delete_word_right, (:alt, 'd') => :delete_word_right,
    (:ctrl, 'u') => :delete_to_start, (:ctrl, 'k') => :delete_to_end,
)

const DEFAULTKEYBINDINGS = Dict(KEYCOMMANDS)
keybinding(pair::Pair) = pair
keybinding(binding::NamedTuple) = (Symbol(binding.key), only(binding.character)) => Symbol(binding.command)
keybindings(overrides=()) = merge(DEFAULTKEYBINDINGS, Dict(keybinding.(collect(overrides))))
keycommand(key::Tuple, bindings=DEFAULTKEYBINDINGS) = keycommand(key, Dict(bindings))
keycommand(key::Tuple, bindings::AbstractDict) = get(bindings, key, :edit)
keylabel(key::Tuple) = keylabel(Val(first(key)), last(key))
keylabel(::Val{Key}, character) where Key = get((enter="Enter", escape="Esc", tab="Tab", backtab="Shift+Tab", pageup="PgUp", pagedown="PgDn", home="Home", end_key="End", ctrl_end="Ctrl+End", alt_pageup="Alt+PgUp", alt_pagedown="Alt+PgDn"), Key, join(uppercasefirst.(split(string(Key), '_')), "+"))
keylabel(::Val{:char}, character) = string(character)
keylabel(::Val{:ctrl}, character) = "Ctrl+$(uppercase(character))"
keylabel(::Val{:alt}, character) = "Alt+$(uppercase(character))"

# Tachikoma's KeyEvent drops modifiers on most navigation keys and Enter.
# Recover only chords we use from its per-event raw-byte capture. Default Ghostty
# encodes Option+Left/Right as the legacy Meta+B/F sequences even in Kitty mode.
function terminalkey(key::Tuple, raw::AbstractString)
    raw == "\eb" && return (:alt, 'b')
    raw == "\ef" && return (:alt, 'f')
    raw == "\ed" && return (:alt, 'd')
    raw in ("\e\x7f", "\e\x08") && return (:alt_backspace, '\0')
    startswith(raw, "\e[") || return key
    raw == "\e[27;2;13~" && return (:shift_enter, '\0')
    chord = match(r"^\e\[(\d+)(?::[\d:]*)?;(\d+)(?::[123])?(?:;([\d:]+))?([A-Za-z~])$", raw)
    chord === nothing && return key
    code, mod, text, final = chord.captures
    modifiers = something(tryparse(Int, mod), 1) - 1
    # Caps Lock and Num Lock may be included in the Kitty modifier field.
    modifiers &= 0x3f
    if final == "u" && code == "13"
        modifiers == 1 && return (:shift_enter, '\0')
        modifiers != 0 && return (:unknown, '\0')  # Don't send a prompt on an unsupported chord.
    end
    (code, modifiers, final) == ("127", 2, "u") && return (:alt_backspace, '\0')
    if modifiers == 2
        if final == "u" && text === nothing
            code == "98" && return (:alt, 'b')
            code == "102" && return (:alt, 'f')
            code == "100" && return (:alt, 'd')
        end
        final == "~" && code == "3" && return (:alt_delete, '\0')
        final == "~" && code == "5" && return (:alt_pageup, '\0')
        final == "~" && code == "6" && return (:alt_pagedown, '\0')
    end
    if modifiers in (2, 4)
        final == "D" && return (:alt, 'b')
        final == "C" && return (:alt, 'f')
    end
    if modifiers == 4
        final == "H" && return (:ctrl_home, '\0')
        final == "F" && return (:ctrl_end, '\0')
    end
    key
end

const KEYHELP = (
    :submit => "Send message", :newline => "Insert newline", :complete => "Complete slash command / next session if empty",
    :cancel => "Clear selection / close help / stop active run", :clear => "Clear draft / press twice to exit", :exit => "Exit on empty draft / delete forward",
    :dictate => "Record dictation", :voice => "Start or stop live voice",
    :tool_details => "Expand or collapse tool calls", :thinking => "Cycle thinking level", :model => "Enter a model ID when draft is empty", :copy => "Copy selection or last assistant reply",
    :mouse => "Toggle mouse controls / native terminal selection",
    :previous => "Previous session", :next => "Next session", :history => "Move up/down / browse sent prompts at the edges",
    :scroll => "Scroll transcript", :top => "Top of transcript", :bottom => "Follow current output", :hotkeys => "Show this list",
    :left => "Move left", :right => "Move right", :line_start => "Start of line", :line_end => "End of line",
    :word_left => "Previous word", :word_right => "Next word", :delete_word_left => "Delete previous word",
    :delete_word_right => "Delete next word", :delete_to_start => "Delete to line start", :delete_to_end => "Delete to line end",
)

bindingmap(bindings::AbstractDict) = bindings
bindingmap(bindings) = Dict(bindings)
function bindinglabels(bindings, options)
    mapping = bindingmap(bindings)
    preferred = first.(KEYCOMMANDS)
    ordered = (preferred..., sort!(setdiff(collect(keys(mapping)), preferred); by=string)...)
    (join(Iterators.take((keylabel(key) for key in ordered if get(mapping, key, :edit) === action), count), "/") => label for (action, label, count) in options)
end

function bindinghints(bindings; mouse=false, selecting=false, width=typemax(Int))
    groups = ((:submit, "send", 1), (:cancel, selecting ? "deselect" : "stop", 1), (:tool_details, "tools", 1), (:dictate, "dictate", 1), (:voice, "voice", 1), (:hotkeys, "keys", 1), (:mouse, mouse ? "native" : "mouse", 1), (:scroll, "scroll", 1), (:complete, "complete", 1), (:exit, "exit", 1))
    selecting && (groups = ((:copy, "copy", 1), groups...))
    hints = String[]
    for (chords, label) in bindinglabels(bindings, groups)
        isempty(chords) && continue
        hint = "$chords $label"
        cells = textwidth(hint) + (isempty(hints) ? 0 : 2)
        cells > width && continue
        width -= cells
        push!(hints, hint)
    end
    join(hints, "  ")
end

function bindinghelp(bindings)
    ["$chords  ·  $label" for (chords, label) in bindinglabels(bindings, ((action, label, typemax(Int)) for (action, label) in KEYHELP)) if !isempty(chords)]
end
