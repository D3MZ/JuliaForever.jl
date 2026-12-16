const COMMANDS = map(((argument, description),) -> (; argument, description), (
    new=("NAME", "New session"),
    switch=("NAME", "Switch session"),
    model=("ID", "Choose model"),
    thinking=("LEVEL", "Thinking effort"),
    themes=(nothing, "Change theme"),
    agents=(nothing, "View agent runs"),
    cancel=(nothing, "Stop running agents"),
    questions=(nothing, "Review requests"),
    answer=("ID ANSWER", "Reply with text or a choice number"),
    project=("NAME", "New project"),
    fork=("NAME [THROUGH]", "Branch session"),
    resume=("NAME", "Restore history"),
    compact=("[SUMMARY]", "Summarize context"),
    skills=("NAMES", "Choose skills"),
    policy=("[ask|allow|deny]", "Tool approvals"),
    schedules=("[pause|resume|run|delete ID]", "Automations & history"),
    emit=("EVENT", "Trigger event"),
    connections=(nothing, "Keychain connections"),
    devices=("[revoke ID]", "Paired devices"),
    mesh=(nothing, "Connect computers"),
    settings=(nothing, "Settings"),
    fastmodel=("ID|off", "Fast model"),
    fastthinking=("LEVEL", "Fast thinking effort"),
    var"reset-ui"=(nothing, "Reset workspace"),
    help=(nothing, "Show available commands"),
    login=(nothing, ""),
    web=("", ""),
    pair=("", ""),
    hotkeys=(nothing, ""),
    voice=(nothing, ""),
    quit=(nothing, ""),
))
commanddraft(name) = COMMANDS[name].argument === nothing ? "/$name" : "/$name "
const SLASHCOMMANDS = Dict("/$name" => name for name in keys(COMMANDS))
commandsyntax(name) = rstrip("/$name $(something(COMMANDS[name].argument, ""))")
commandhelp() = join((commandsyntax(name) for name in keys(COMMANDS) if name ∉ (:help, :pair)), " · ")

struct InvalidCommand
    message::String
end

Base.show(io::IO, failure::InvalidCommand) = print(io, failure.message)

function command(text)
    words = split(text; limit=2)
    name = get(SLASHCOMMANDS, get(words, 1, ""), :submit)
    (; name, argument=String(name === :submit ? text : get(words, 2, "")))
end

commandcompletions(prefix) = startswith(prefix, "/") ? sort!([name for name in keys(SLASHCOMMANDS) if startswith(name, prefix)]) : String[]

struct Commands <: Component end
implementation(::Commands) = command
