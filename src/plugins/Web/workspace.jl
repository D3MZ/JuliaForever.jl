struct ScreenOutput{T}
    id::UUID
    anchor::Int
    content::T
end
ScreenOutput(anchor, content) = ScreenOutput(uuid4(), anchor, content)
const BrowserOutput = Union{ScreenOutput{String},ScreenOutput{Asset}}

mutable struct WebScene
    generation::UInt
    inline::Vector{BrowserOutput}
    panels::Vector{Pair{Symbol,BrowserOutput}}
end
WebScene() = WebScene(0, BrowserOutput[], Pair{Symbol,BrowserOutput}[])

struct WebWorkspace
    scenes::Lockable{Dict{Symbol,WebScene},ReentrantLock}
end
WebWorkspace() = WebWorkspace(Lockable(Dict{Symbol,WebScene}()))

function scene(workspace, session)
    lock(workspace.scenes) do scenes
        scene = get(WebScene, scenes, session)
        (; inline=copy(scene.inline), panels=copy(scene.panels))
    end
end

function reset!(workspace::WebWorkspace, session, messages)
    lock(workspace.scenes) do scenes
        scene = get!(WebScene, scenes, session)
        scene.generation += one(scene.generation)
        empty!(scene.inline)
        empty!(scene.panels)
        foreach(id -> delete!(scenes, id), messages)
    end
    workspace
end

struct WebScreen{A,F} <: AbstractDisplay
    workspace::WebWorkspace
    session::Symbol
    chat::Symbol
    generation::UInt
    anchor::Int
    assets::A
    notify::F
end

function applyscreen!(scene, output::ScreenOutput)
    push!(scene.inline, output)
    scene
end

applyscreen!(scene, entry::Pair{Symbol}) = setpanel!(scene, entry)

sceneslot(screen, ::ScreenOutput) = screen.session
sceneslot(screen, ::Pair) = screen.chat

function publishscreen(screen::WebScreen, output)
    updated = lock(screen.workspace.scenes) do scenes
        if scenes[screen.chat].generation == screen.generation
            applyscreen!(get!(WebScene, scenes, sceneslot(screen, output)), output)
            true
        else
            false
        end
    end
    updated ? (screen.notify(screen.session); "Updated workspace.") : (; error="This turn's workspace has been reset.")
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

Base.display(screen::WebScreen, value) = publishscreen(screen, ScreenOutput(screen.anchor, browsercontent(screen.assets, value)))
Base.display(screen::WebScreen, (name, value)::Pair{Symbol}) = publishscreen(screen, name => ScreenOutput(screen.anchor, browsercontent(screen.assets, value)))
Base.display(screen::WebScreen, entry::Pair{Symbol,Nothing}) = publishscreen(screen, entry)
Base.display(screen::WebScreen, asset::Asset) = publishscreen(screen, ScreenOutput(screen.anchor, asset))

workspacegeneration(workspace, session) = lock(scenes -> get!(WebScene, scenes, session).generation, workspace.scenes)

function scopedattachments()
    target = SCREEN_ATTACHMENTS[]
    target === nothing ? Asset[] : collect(attachments(target))
end

function readattachment(id)
    files = scopedattachments()
    index = findfirst(asset -> string(asset.id) == string(id), files)
    index === nothing ? nothing : assetbytes(ASSET_SOURCE[], files[index])
end

const SCREEN_ATTACHMENTS = ScopedValues.ScopedValue{Union{Nothing,Session}}(nothing)

function webagent(agent, workspace, session, signal)
    assets = assetsource(get(agent.plugins, :assets, nothing))
    generation = workspacegeneration(workspace, session)
    adapter = (operation, current) -> begin
        scope = WebScreen(workspace, current.id, session, generation, length(current.history), assets, signal)
        ScopedValues.with(operation, SCREEN_TARGET => scope, SCREEN_ATTACHMENTS => current, ASSET_SOURCE => assets)
    end
    displays = screenagent(agent, adapter, :web_display; bindings=(attachments=scopedattachments, attachment=readattachment))
    webmedia(displays, get(displays.plugins, :image_generation, nothing), adapter, assets)
end

webmedia(agent, images, adapter, assets) = agent
webmedia(agent, images::CodexImages, adapter, assets::Assets) = get(agent.plugins, :screen, nothing) isa Screen ? webimages(agent, images, adapter, assets) : agent

function webimages(agent, images, adapter, assets)
    generate = request -> begin
        result = images(request)
        asset = store(assets, "generated.png", "image/png", read(result.path))
        adapter(() -> display(Screen(), asset), request.session)
        (; artifact=asset.id, mime=asset.mime)
    end
    Agent(merge(agent.plugins, (; image_generation=generate)), agent.settings; scheduler=agent.scheduler)
end

outputassets(scene) = (item.content for item in Iterators.flatten((scene.inline, (last(panel) for panel in scene.panels))) if item.content isa Asset)
