struct Service{Role,F}
    call::F
end

Service{Role}(call) where Role = Service{Role,typeof(call)}(call)
(service::Service)(arguments...) = service.call(arguments...)

components(plugins::NamedTuple; scope=()) = Tuple(Component(name; scope, provides=(Service{name},)) do
    Service{name}(callback), Returns(nothing)
end for (name, callback) in pairs(plugins))

pluginvalues(runtime, names::Tuple; scope=()) = NamedTuple{names}(Tuple(runtime[Service{name}, scope].call for name in names))
