const COMMANDS_WITH_ARGUMENTS = (:new, :switch, :fork, :resume, :model, :thinking, :fastmodel, :fastthinking, :skills, :compact, :web, :pair)
const SLASHCOMMANDS = Dict("/" * string(name) => name for name in (COMMANDS_WITH_ARGUMENTS..., :agents, :cancel, :login, :settings, :themes, :hotkeys, :voice, Symbol("reset-ui"), :help, :quit))

struct InvalidCommand
    message::String
end

Base.show(io::IO, failure::InvalidCommand) = print(io, failure.message)

function command(text::AbstractString)
    words = split(text; limit=2)
    name = get(SLASHCOMMANDS, get(words, 1, ""), :submit)
    (; name, argument=String(name === :submit ? text : get(words, 2, "")))
end

commandcompletions(prefix::AbstractString) = startswith(prefix, "/") ? sort!([name for name in keys(SLASHCOMMANDS) if startswith(name, prefix)]) : String[]

builtin!(:commands, _ -> command; name="Commands", description="Parse session, model, and control commands.", category="Core")
