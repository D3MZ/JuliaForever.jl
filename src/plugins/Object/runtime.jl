import Serialization

const LiveValue = Union{Agent,Run,RunHandle,ToolRequest,ToolScope,CodeMode,Host,Authentication,ChatGPTCredential,InferenceRequest}
Serialization.serialize(serializer::Serialization.AbstractSerializer, value::LiveValue) = serialize(serializer, nameof(typeof(value)))
Base.write(objects::Objects, value::Union{LiveValue,Function,Module,Task,IO}) = write(objects, nameof(typeof(value)))
