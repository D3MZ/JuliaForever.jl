const KEYCOMMANDS = ((:enter, '\0') => :submit, (:escape, '\0') => :quit, (:ctrl, 'x') => :cancel, (:tab, '\0') => :next, (:backtab, '\0') => :previous, (:pageup, '\0') => :scroll, (:pagedown, '\0') => :scroll, (:home, '\0') => :scroll, (:end_key, '\0') => :scroll)

const DEFAULTKEYBINDINGS = Dict(KEYCOMMANDS)
keybinding(pair::Pair) = pair
keybinding(binding::NamedTuple) = (Symbol(binding.key), only(binding.character)) => Symbol(binding.command)
keybindings(overrides=()) = merge(DEFAULTKEYBINDINGS, Dict(keybinding.(collect(overrides))))
keycommand(key::Tuple, bindings=DEFAULTKEYBINDINGS) = keycommand(key, Dict(bindings))
keycommand(key::Tuple, bindings::AbstractDict) = get(bindings, key, :edit)
keylabel(key::Tuple) = keylabel(Val(first(key)), last(key))
keylabel(::Val{Key}, character) where Key = get((enter="Enter", escape="Esc", tab="Tab", backtab="Shift+Tab", pageup="PgUp", pagedown="PgDn", home="Home", end_key="End"), Key, join(uppercasefirst.(split(string(Key), '_')), "+"))
keylabel(::Val{:char}, character) = string(character)
keylabel(::Val{:ctrl}, character) = "Ctrl+$(uppercase(character))"

function bindinghints(bindings)
    mapping = bindings isa AbstractDict ? bindings : Dict(bindings)
    preferred = first.(KEYCOMMANDS)
    ordered = (preferred..., sort!(setdiff(collect(keys(mapping)), preferred); by=string)...)
    groups = ((:submit, "send", 1), (:next, "session", 1), (:scroll, "scroll", 2), (:cancel, "stop", 1), (:quit, "quit", 1))
    hints = (join(Iterators.take((keylabel(key) for key in ordered if get(mapping, key, :edit) === action), count), "/") => label for (action, label, count) in groups)
    join(("$chords $label" for (chords, label) in hints if !isempty(chords)), "  ")
end
