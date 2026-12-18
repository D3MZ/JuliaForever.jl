struct ScreenOutput{T}
    id::UUID
    session::Symbol
    anchor::Int
    content::T
end
ScreenOutput(screen, content) = ScreenOutput(uuid4(), screen.session, screen.anchor, content)
const BrowserOutput = Union{ScreenOutput{String},ScreenOutput{Asset}}

const WebScene = Scene{BrowserOutput,BrowserOutput}

struct WebScreen{H,A} <: AbstractDisplay
    host::H
    chat::Symbol
    session::Symbol
    generation::Int
    anchor::Int
    assets::A
end

fork(change::ScreenChange, ids) = ScreenChange(fork(change.value, ids))
fork(output::ScreenOutput, ids) = ScreenOutput(output.id, get(ids, output.session, output.session), output.anchor, output.content)
fork(panel::Pair{Symbol,<:ScreenOutput}, ids) = first(panel) => fork(last(panel), ids)
fork(panel::Pair{Symbol,Nothing}, ids) = panel

references(output::ScreenOutput) = references(output.content)
references(change::ScreenChange) = references(change.value)
references(panel::Pair{Symbol}) = references(last(panel))

generation(chat::Session) = something(findlast(event -> event isa ScreenReset, chat.history), 0)
sceneslot(chat, output::ScreenOutput) = output.session
sceneslot(chat, ::Pair) = chat.id
scene(workspace, session) = get(WebScene, workspace, session)

function scenes(chat::Session)
    workspace = Dict{Symbol,WebScene}()
    changes = Iterators.drop(events(chat), generation(chat))
    for event in Iterators.filter(event -> event isa ScreenChange, changes)
        output = event.value
        push!(get!(WebScene, workspace, sceneslot(chat, output)), output)
    end
    workspace
end

# The chat journal orders named replacements and resets across concurrent turns.
function record!(value, chat, change::ScreenEvent)
    state = value[]
    commit = Commit(chat.id, chat, (change,))
    state.agent.journal(:append, commit)
    value[] = remember(state, restore(commit))
end

function publishscreen(screen::WebScreen, output)
    updated = lock(screen.host.state) do value
        chat = value[].sessions[screen.chat]
        attached = generation(chat) == screen.generation
        attached && record!(value, chat, ScreenChange(output))
        attached
    end
    if updated
        publishhost!(screen.host, Notice(screen.session, :display, :workspace, nothing))
        "Updated workspace."
    else
        :detached
    end
end

browsercontent(::Assets, text::AbstractString) = String(text)
browsercontent(::Nothing, value) = sprint(show, MIME"text/plain"(), value)
browsercontent(::Nothing, text::AbstractString) = String(text)

function browsercontent(assets::Assets, value)
    types = (MIME"image/png"(), MIME"image/svg+xml"(), MIME"text/html"(), MIME"text/plain"())
    browsercontent(assets, first(mime for mime in types if showable(mime, value)), value)
end

representation(mime, value) = repr(mime, value)
representation(mime, text::AbstractString) = text
representation(mime, bytes::AbstractVector{UInt8}) = istextmime(mime) ? String(copy(bytes)) : bytes

browsercontent(assets::Assets, bytes::Vector{UInt8}) = browsercontent(assets, MIME(first(eachsplit(HTTP.sniff(bytes), ';'))), bytes)
browsercontent(::Assets, mime::MIME"text/plain", value) = "```\n" * representation(mime, value) * "\n```"
browsercontent(::Assets, mime::MIME"text/markdown", value) = String(representation(mime, value))

function browsercontent(assets::Assets, mime::MIME, value)
    type = string(mime)
    extension = first(eachsplit(last(split(type, '/')), ('+', ';')))
    store(assets, "view.$extension", type, representation(mime, value))
end

function browsercontent(assets::Assets, mime::MIME"text/html", value)
    store(assets, "view.html", string(mime), WEBASSETS["frame.html"].content * representation(mime, value))
end

output(screen::WebScreen, value) = ScreenOutput(screen, browsercontent(screen.assets, value))
output(screen::WebScreen, asset::Asset) = ScreenOutput(screen, asset)
Base.display(screen::WebScreen, value) = publishscreen(screen, output(screen, value))
Base.display(screen::WebScreen, mime::MIME, value) = display(screen, browsercontent(screen.assets, mime, value))
Base.display(screen::WebScreen, mime::MIME, (name, value)::Pair{Symbol}) = display(screen, name => browsercontent(screen.assets, mime, value))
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

resource(mime, bytes) = "data:$mime;base64,$(base64encode(bytes))"
resource(asset::Asset) = resource(asset.mime, read(ASSET_SOURCE[], asset))

function webagent(agent, host, session)
    assets = assetsource(get(agent.plugins, :assets, nothing))
    version = generation(hoststate(host).sessions[session])
    adapter = (operation, current) -> begin
        scope = WebScreen(host, session, current.id, version, length(current.history), assets)
        ScopedValues.with(operation, SCREEN_TARGET => scope, SCREEN_ATTACHMENTS => current, ASSET_SOURCE => assets)
    end
    screenagent(agent, adapter, :web_display; bindings=(; attachments=scopedattachments, attachment=readattachment, resource))
end

outputassets(scene) = (item.content for item in Iterators.flatten((scene.inline, (last(panel) for panel in scene.panels))) if item.content isa Asset)
