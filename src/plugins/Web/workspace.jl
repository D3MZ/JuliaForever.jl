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
    scenes::Base.Lockable{Dict{Symbol,WebScene},ReentrantLock}
end
WebWorkspace() = WebWorkspace(Base.Lockable(Dict{Symbol,WebScene}()))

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
    nothing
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
    nothing
end

function applyscreen!(scene, (name, output)::Pair{Symbol})
    position = findfirst(panel -> first(panel) === name, scene.panels)
    if output === nothing
        position === nothing || deleteat!(scene.panels, position)
    elseif position === nothing
        push!(scene.panels, name => output)
    else
        scene.panels[position] = name => output
    end
    nothing
end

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

const FRAME_SHELL = """
<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<style>:root{background:var(--jf-bg,transparent);color:var(--jf-text,CanvasText)}body{margin:0;font-family:system-ui,sans-serif}</style>
<script>
addEventListener('message', event => {
    if (event.source !== parent || !event.data?.jfViewTheme) return;
    const { background, text, scheme } = event.data.jfViewTheme;
    const style = document.documentElement.style;
    style.setProperty('--jf-bg', background);
    style.setProperty('--jf-text', text);
    style.colorScheme = scheme;
});
addEventListener('DOMContentLoaded', () => {
    const resize = () => parent.postMessage({jfViewHeight: Math.ceil(document.body.getBoundingClientRect().height)}, '*');
    new ResizeObserver(resize).observe(document.body);
});
</script>
"""

function browsercontent(assets::Assets, value)
    if showable(MIME"image/png"(), value)
        store(assets, "view.png", "image/png", repr(MIME"image/png"(), value))
    elseif showable(MIME"text/html"(), value)
        store(assets, "view.html", "text/html", FRAME_SHELL * repr(MIME"text/html"(), value))
    else
        "```\n" * sprint(show, MIME"text/plain"(), value) * "\n```"
    end
end

Base.display(screen::WebScreen, value) = publishscreen(screen, ScreenOutput(screen.anchor, browsercontent(screen.assets, value)))
Base.display(screen::WebScreen, (name, value)::Pair{Symbol}) = publishscreen(screen, name => ScreenOutput(screen.anchor, browsercontent(screen.assets, value)))
Base.display(screen::WebScreen, entry::Pair{Symbol,Nothing}) = publishscreen(screen, entry)
Base.display(screen::WebScreen, asset::Asset) = publishscreen(screen, ScreenOutput(screen.anchor, asset))

function workspacegeneration(workspace, session)
    lock(scenes -> get!(WebScene, scenes, session).generation, workspace.scenes)
end

const WEB_DISPLAY_INSTRUCTIONS = """
Use the Julia workspace's `screen` to show results:
- `display(screen, value)` appends an inline view. Strings render as Markdown; PNG and HTML show methods supply their rich representation.
- `display(screen, :name => value)` mounts or replaces a named panel. `:workspace` takes over the workspace without hiding host controls. Pass `:name => nothing` to remove a panel.
- Use `HTML(...)` for isolated browser views. Inline styles and scripts can run; network requests and host APIs are not available to those views.
- `attachments()` lists submitted files in this turn's history. `attachment(id)` returns bytes for a file's UUID.
"""

function scopedattachments()
    target = SCREEN_ATTACHMENTS[]
    target === nothing ? Asset[] : collect(attachments(target))
end

function readattachment(id)
    files = scopedattachments()
    index = findfirst(asset -> string(asset.id) == string(id), files)
    index === nothing ? nothing : assetbytes(ASSET_SOURCE[], files[index])
end

const SCREEN_ATTACHMENTS = Base.ScopedValues.ScopedValue{Union{Nothing,Session}}(nothing)

function webagent(agent, workspace, session, signal)
    assets = assetsource(get(agent.plugins, :assets, nothing))
    generation = workspacegeneration(workspace, session)
    adapter = (operation, current) -> begin
        scope = WebScreen(workspace, current.id, session, generation, length(current.history), assets, signal)
        Base.ScopedValues.with(operation, SCREEN_TARGET => scope, SCREEN_ATTACHMENTS => current, ASSET_SOURCE => assets)
    end
    displays = screenagent(agent, adapter, WEB_DISPLAY_INSTRUCTIONS; bindings=(attachments=scopedattachments, attachment=readattachment))
    webmedia(displays, get(displays.plugins, :image_generation, nothing), adapter, assets)
end

webmedia(agent, images, adapter, assets) = agent
function webmedia(agent, images::CodexImages, adapter, assets::Assets)
    get(agent.plugins, :screen, nothing) isa Screen || return agent
    generate = request -> begin
        result = images(request)
        asset = store(assets, "generated.png", "image/png", read(result.path))
        adapter(() -> display(Screen(), asset), request.session)
        (; artifact=asset.id, mime=asset.mime)
    end
    AgentSpec(merge(agent.plugins, (; image_generation=generate)), agent.settings)
end

outputassets(scene) = (item.content for item in Iterators.flatten((scene.inline, (last(panel) for panel in scene.panels))) if item.content isa Asset)
