toolcatalog(tools) = map(schema, values(tools))
const CHAT_ROLES = (:questions, :controls, :automations, :keychain)
basetools() = plugintools(filter(entry -> entry.role ∉ CHAT_ROLES, DEFAULTENTRIES))
