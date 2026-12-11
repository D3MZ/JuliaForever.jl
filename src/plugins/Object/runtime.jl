import Serialization

Serialization.serialize(serializer::Serialization.AbstractSerializer, value::Union{Agent,Run,RunHandle,ToolRequest,ToolScope,CodeMode,Host,Authentication,ChatGPTCredential,InferenceRequest}) = throw(ObjectSerialization(string(nameof(typeof(value)))))
