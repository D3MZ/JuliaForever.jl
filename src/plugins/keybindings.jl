keychord(key::Symbol) = (key, '\0')
keychord(key::Tuple) = key
function keychord(key::AbstractString)
    parts = split(key, '+'; limit=2)
    Symbol(first(parts)), length(parts) == 1 ? '\0' : only(last(parts))
end
const KEYCOMMANDS = Tuple(keychord(key) => Symbol(binding.action) for binding in DEFAULTS.keybindings for key in binding.keys)

const DEFAULTKEYBINDINGS = Dict(KEYCOMMANDS)
keybinding(pair::Pair) = pair
keybinding(binding::NamedTuple) = (Symbol(binding.key), only(binding.character)) => Symbol(binding.command)
keybindings(overrides=()) = merge(DEFAULTKEYBINDINGS, Dict(keybinding.(collect(overrides))))
keycommand(key::Tuple, bindings=DEFAULTKEYBINDINGS) = keycommand(key, Dict(bindings))
keycommand(key::Tuple, bindings::AbstractDict) = get(bindings, key, :edit)
keylabel(key::Tuple) = keylabel(Val(first(key)), last(key))
keylabel(key::AbstractString) = get((escape="Esc", backtab="Shift+Tab", pageup="PgUp", pagedown="PgDn"), Symbol(key), uppercasefirst(key))
keylabel(::Val{Key}, character) where Key = join(keylabel.(split(string(Key), '_')), "+")
keylabel(::Val{:end_key}, character) = keylabel("end")
keylabel(::Val{:char}, character) = string(character)
keylabel(::Val{:ctrl}, character) = "Ctrl+$(uppercase(character))"
keylabel(::Val{:alt}, character) = "Alt+$(uppercase(character))"

const KEYHELP = Tuple(Symbol(binding.action) => binding.description for binding in DEFAULTS.keybindings)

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

function fit(hints, width)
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

bindinghelp(bindings) = ["$chords  ·  $label" for (chords, label) in bindinglabels(bindings, ((action, label, typemax(Int)) for (action, label) in KEYHELP)) if !isempty(chords)]

struct Keybindings <: Component end
implementation(::Keybindings) = keybindings

componenttitle(::Type{Keybindings}) = "Key bindings"
