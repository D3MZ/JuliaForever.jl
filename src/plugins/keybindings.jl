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

const KEYHELP = (
    :submit => "Send message", :newline => "Insert newline", :complete => "Choose a slash command / next chat if empty",
    :cancel => "Clear selection / close help / stop active run", :clear => "Clear draft / press twice to exit", :exit => "Exit on empty draft / delete forward",
    :dictate => "Record dictation", :voice => "Start or stop live voice",
    :tool_details => "Expand or collapse tool calls", :thinking => "Cycle thinking level", :model => "Choose or enter a model ID", :copy => "Copy selection or last assistant reply",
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

const KeyHints = Vector{Pair{String,Int}}

keyhints(bindings) = ntuple(i -> keyhints(bindings, iseven(i), i > 2), 4)
function keyhints(bindings, mouse, selecting)
    groups = ((:submit, "send", 1), (:cancel, selecting ? "deselect" : "stop", 1), (:tool_details, "tools", 1), (:dictate, "dictate", 1), (:voice, "voice", 1), (:hotkeys, "keys", 1), (:mouse, mouse ? "native" : "mouse", 1), (:scroll, "scroll", 1), (:complete, "commands", 1), (:model, "model", 1), (:exit, "exit", 1))
    selecting && (groups = ((:copy, "copy", 1), groups...))
    hints = KeyHints()
    for (chords, label) in bindinglabels(bindings, groups)
        if !isempty(chords)
            hint = "$chords $label"
            push!(hints, hint => textwidth(hint))
        end
    end
    hints
end

function fit(hints::KeyHints, width)
    visible = String[]
    for (hint, cells) in hints
        columns = cells + (isempty(visible) ? 0 : 2)
        if columns <= width
            width -= columns
            push!(visible, hint)
        end
    end
    join(visible, "  ")
end

function bindinghelp(bindings)
    ["$chords  ·  $label" for (chords, label) in bindinglabels(bindings, ((action, label, typemax(Int)) for (action, label) in KEYHELP)) if !isempty(chords)]
end

builtin!(:keybindings, _ -> keybindings; name="Key bindings", description="Map input keys to semantic actions.", category="Core")
