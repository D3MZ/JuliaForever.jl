struct ScreenOutput{T}
    id::UUID
    session::Symbol
    anchor::Int
    content::T
end
ScreenOutput(screen, content) = ScreenOutput(uuid4(), screen.session, screen.anchor, content)
const BrowserOutput = Union{ScreenOutput{String},ScreenOutput{Asset}}

const WebScene = Scene{BrowserOutput,BrowserOutput}

struct WebWorkspace
    scenes::Lockable{Dict{Symbol,WebScene},ReentrantLock}
end
WebWorkspace() = WebWorkspace(Lockable(Dict{Symbol,WebScene}()))

scene(workspace, session) = lock(scenes -> copy(get(WebScene, scenes, session)), workspace.scenes)

function reset!(workspace::WebWorkspace, session, messages)
    lock(workspace.scenes) do scenes
        delete!(scenes, session)
        foreach(id -> delete!(scenes, id), messages)
    end
    workspace
end

struct WebScreen{A,F} <: AbstractDisplay
    workspace::WebWorkspace
    session::Symbol
    chat::Symbol
    root::WebScene
    anchor::Int
    assets::A
    notify::F
end

sceneslot(screen, ::ScreenOutput) = screen.session
sceneslot(screen, ::Pair) = screen.chat

function publishscreen(screen::WebScreen, output)
    updated = lock(screen.workspace.scenes) do scenes
        attached = get(scenes, screen.chat, nothing) === screen.root
        attached && push!(get!(WebScene, scenes, sceneslot(screen, output)), output)
        attached
    end
    updated ? (screen.notify(screen.session); "Updated workspace.") : :detached
end

browsercontent(::Assets, text::AbstractString) = String(text)
browsercontent(::Nothing, value) = sprint(show, MIME"text/plain"(), value)
browsercontent(::Nothing, text::AbstractString) = String(text)

function browsercontent(assets::Assets, value)
    if showable(MIME"image/png"(), value)
        store(assets, "view.png", "image/png", repr(MIME"image/png"(), value))
    elseif showable(MIME"text/html"(), value)
        store(assets, "view.html", "text/html", WEBASSETS["frame.html"].content * repr(MIME"text/html"(), value))
    else
        "```\n" * sprint(show, MIME"text/plain"(), value) * "\n```"
    end
end

output(screen::WebScreen, value) = ScreenOutput(screen, browsercontent(screen.assets, value))
output(screen::WebScreen, asset::Asset) = ScreenOutput(screen, asset)
Base.display(screen::WebScreen, value) = publishscreen(screen, output(screen, value))
Base.display(screen::WebScreen, (name, value)::Pair{Symbol}) = publishscreen(screen, name => output(screen, value))
Base.display(screen::WebScreen, entry::Pair{Symbol,Nothing}) = publishscreen(screen, entry)

function scopedattachments()
    target = SCREEN_ATTACHMENTS[]
    target === nothing ? Asset[] : collect(attachments(target))
end

function readattachment(id)
    asset = first(asset for asset in scopedattachments() if string(asset.id) == string(id))
    read(ASSET_SOURCE[], asset)
end

const SCREEN_ATTACHMENTS = ScopedValues.ScopedValue{Union{Nothing,Session}}(nothing)

function webagent(agent, workspace, session, signal)
    assets = assetsource(get(agent.plugins, :assets, nothing))
    root = lock(scenes -> get!(WebScene, scenes, session), workspace.scenes)
    adapter = (operation, current) -> begin
        scope = WebScreen(workspace, current.id, session, root, length(current.history), assets, signal)
        ScopedValues.with(operation, SCREEN_TARGET => scope, SCREEN_ATTACHMENTS => current, ASSET_SOURCE => assets)
    end
    screenagent(agent, adapter, :web_display; bindings=(attachments=scopedattachments, attachment=readattachment))
end

outputassets(scene) = (item.content for item in Iterators.flatten((scene.inline, (last(panel) for panel in scene.panels))) if item.content isa Asset)
