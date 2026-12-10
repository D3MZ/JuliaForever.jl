toolplan(request) = request.catalog[request.call.name].plan(request.call.arguments)
toolschema(tool::ToolSpec) = (; tool.name, tool.description, tool.parameters)
toolcatalog(tools::NamedTuple) = map(toolschema, values(tools))

const STRINGPROPERTY = (type="string",)
const INTEGERPROPERTY = (type="integer",)
const BOOLEANPROPERTY = (type="boolean",)
parameters(properties; required=Tuple(keys(properties))) = (type="object", properties, required=String.(required))

basetools() = plugintools(DEFAULTENTRIES)

builtin!(:tools, _ -> toolplan; name="Tool routing", description="Resolve tool calls to component operations.", category="Core")
