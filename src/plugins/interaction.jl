struct DraftAction{F}
    label::String
    apply::F
end

struct SessionLauncher{F}
    label::String
    open::F
end

(action::DraftAction)(arguments...) = action.apply(arguments...)
(launcher::SessionLauncher)(arguments...) = launcher.open(arguments...)

interaction(name, service) = nothing
interaction(name, service::DraftAction) = (; id=string(name), kind="draft", service.label)
interaction(name, service::SessionLauncher) = (; id=string(name), kind="session", service.label)
interactions(plugins) = Tuple(item for (name, service) in pairs(plugins) for item in (interaction(name, service),) if item !== nothing)
