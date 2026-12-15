const COMMANDS = map(((argument, description),) -> (; argument, description), (
    new=("NAME", "Start a new session"),
    switch=("NAME", "Switch to a session"),
    fork=("NAME [THROUGH]", "Branch the current history"),
    resume=("NAME", "Restore saved history"),
    model=("ID", "Choose a model"),
    thinking=("LEVEL", "Set thinking effort"),
    skills=("NAMES", "Select instruction resources"),
    questions=(nothing, "Review pending decisions"),
    answer=("ID ANSWER", "Reply with text or a choice number"),
    policy=("[ask|allow|deny]", "Tool approvals for this conversation"),
    project=("NAME", "Create a project and open its chat"),
    schedules=("[pause|resume|run|delete ID]", "Schedules and execution history"),
    emit=("EVENT", "Trigger matching automations"),
    connections=(nothing, "Saved Keychain operations"),
    devices=("[revoke ID]", "Paired browsers and expiration"),
    agents=(nothing, "Inspect running agents"),
    cancel=(nothing, "Stop the selected run"),
    compact=("[SUMMARY]", "Append a context summary"),
    settings=(nothing, "Inspect model mergesettings"),
    fastmodel=("ID|off", "Set the Fast model"),
    fastthinking=("LEVEL", "Set Fast thinking effort"),
    themes=(nothing, "Choose a theme"),
    var"reset-ui"=(nothing, "Clear display overrides"),
    help=(nothing, "Show available commands"),
    login=(nothing, ""),
    web=("", ""),
    pair=("", ""),
    hotkeys=(nothing, ""),
    voice=(nothing, ""),
    quit=(nothing, ""),
))
const COMMANDS_WITH_ARGUMENTS = Tuple(name for (name, specification) in pairs(COMMANDS) if specification.argument !== nothing)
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
