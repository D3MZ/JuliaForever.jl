toolplan(request) = request.catalog[request.call.name].plan(request.call.arguments)
toolschema(tool::ToolSpec) = (; tool.name, tool.description, tool.parameters)
toolcatalog(tools) = map(toolschema, values(tools))

const STRINGPROPERTY = (type="string",)
const INTEGERPROPERTY = (type="integer",)
const BOOLEANPROPERTY = (type="boolean",)
parameters(properties; required=Tuple(keys(properties))) = (type="object", properties, required=String.(required))

struct ToolPlan{Role,Operation} end

(::ToolPlan{Role,Operation})(arguments) where {Role,Operation} = Invocation{Role}(Operation, arguments)

struct ParallelTools end
struct SequentialTools end

execution(plan) = SequentialTools()
execution(tool::ToolSpec) = execution(tool.plan)
execution(::Union{ToolPlan{:files,:read},ToolPlan{:files,:list},ToolPlan{:files,:search}}) = ParallelTools()

ToolSpec(role::Symbol, name::Symbol, description, properties; operation::Symbol=name, options...) =
    ToolSpec(name, description, parameters(properties; options...), ToolPlan{role,operation}(), role)

basetools() = plugintools(DEFAULTENTRIES)

struct Tools <: Component end
implementation(::Tools) = toolplan

componenttitle(::Type{Tools}) = "Tool routing"
