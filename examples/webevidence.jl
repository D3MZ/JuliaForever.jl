"""Deterministic provider for browser evidence against the real web component."""

using JuliaForever5, Components
import HTTP, JSON

const EVIDENCEPROMPTS = Dict("Stream a response" => :stream, "Coordinate a review" => :parent, "Inspect component boundaries" => :child, "Register a component" => :register)
const EVIDENCEUSAGE = (input=48, output=32, cached=0, reasoning=0)
const EVIDENCEREPLY = "Interface state stays in the host.\n\nThe web component presents the same sessions, tools, and child runs as the terminal.\n\n- Sessions keep their committed history.\n- Each interface observes its own event subscription.\n- Components are discovered from the running registry.\n\n```julia\nserver = serveweb(host; port=8080)\n```\n\nOpen Components to search the catalogue or change what is enabled."

struct EvidenceProvider
    stream::Channel{Bool}
    child::Channel{Bool}
    waiting::Base.Lockable{Set{Symbol},ReentrantLock}
end

EvidenceProvider() = EvidenceProvider(Channel{Bool}(1), Channel{Bool}(1), Base.Lockable(Set{Symbol}()))
(provider::EvidenceProvider)(request, emit) = evidencereply(last(request.history), provider, emit)
evidencereply(event::UserMessage, provider, emit) = evidencereply(Val(get(EVIDENCEPROMPTS, event.content, :review)), provider, emit)
evidencereply(::Val{:review}, provider, emit) = FinalResponse(EVIDENCEREPLY; usage=EVIDENCEUSAGE)
evidencereply(::Val{:parent}, provider, emit) = ToolRequests((ToolCall(:reviewstarted, :spawn, (name="component-review", prompt="Inspect component boundaries")),); usage=EVIDENCEUSAGE)
evidencereply(::Val{:register}, provider, emit) = ToolRequests((ToolCall(:componentregistered, :registercomponent, (;)),); usage=EVIDENCEUSAGE)
evidencereply(event::ToolsCompleted, provider, emit) = evidencereply(Val(first(event.results).id), provider, emit)
evidencereply(::Val{:reviewstarted}, provider, emit) = FinalResponse("The component review is running in its own session."; usage=EVIDENCEUSAGE)
evidencereply(::Val{:componentregistered}, provider, emit) = FinalResponse("Inspection is available in Components."; usage=EVIDENCEUSAGE)

function evidencegate(provider, name, emit, text)
    lock(waiting -> push!(waiting, name), provider.waiting)
    emit(StreamDelta(:text, text))
    take!(getproperty(provider, name))
    lock(waiting -> delete!(waiting, name), provider.waiting)
end

function evidencereply(::Val{:stream}, provider, emit)
    evidencegate(provider, :stream, emit, "Streaming from an independent Julia task. The composer and component controls remain available.")
    FinalResponse("Streaming completed through the host event feed."; usage=EVIDENCEUSAGE)
end

function evidencereply(::Val{:child}, provider, emit)
    evidencegate(provider, :child, emit, "Checking component boundaries in the child session.")
    FinalResponse("The child review completed independently."; usage=EVIDENCEUSAGE)
end

fixturecontrol(provider, ::Val{:state}) = HTTP.Response(200, ["Content-Type" => "application/json"], JSON.json((; waiting=lock(waiting -> sort!(String.(collect(waiting))), provider.waiting))))
fixturecontrol(provider, ::Val{:stream}) = (put!(provider.stream, true); HTTP.Response(200, "released"))
fixturecontrol(provider, ::Val{:child}) = (put!(provider.child, true); HTTP.Response(200, "released"))
fixturecontrol(provider, server, request) = fixturecontrol(provider, request)
fixturecontrol(provider, server, ::Val{:shutdown}) = (Threads.@spawn(close(server)); HTTP.Response(200, "stopping"))

function webevidence(readyfile; port=0)
    directory = mktempdir()
    provider = EvidenceProvider()
    registrations, registered = Channel{Bool}(Inf), Channel{String}(Inf)
    registercomponent = ToolSpec(:registercomponent, "Register the inspection component in the evidence fixture.", (type="object", properties=(;), required=()), arguments -> Invocation{:evidence}(:register, arguments))
    registerrequest = request -> (put!(registrations, true); take!(registered))
    plugins = merge(baseplugins(; root=directory), (; provider, authentication=Returns(()), journal=MemoryJournal(), logging=Returns(nothing), evidence=registerrequest))
    settings = merge(defaultsettings(), (; model=Model(; model="fixture-local", endpoint="http://127.0.0.1"), authentication=Authentication(; protocol=:none), tools=merge(basetools(), (; registercomponent))))
    host = Host(AgentSpec(; plugins, settings))
    metadata = (evidence=(name="Evidence fixture", description="Deterministic registration tool used by browser checks.", category="Tools"), inspector=(name="Inspection", description="Discovered after a real tool registers a new component.", category="Tools"))
    controller = ComponentController(host; metadata)
    registrationtask = Threads.@spawn for _ in registrations
        register!(controller.runtime, components((; inspector=Returns("Inspection available")))...)
        put!(registered, "Inspection component registered.")
    end
    server = serveweb(host; controller, port)
    control = HTTP.serve!(request -> fixturecontrol(provider, server, Val(Symbol(strip(HTTP.URI(request.target).path, '/')))), "127.0.0.1", 0)
    write(readyfile, JSON.json((; url="http://127.0.0.1:$(HTTP.port(server))", control="http://127.0.0.1:$(HTTP.port(control))", julia=string(VERSION), provider="deterministic-local-fixture", token_accounting="Fixed provider fixture fields; not tokenizer measurements.", usage=EVIDENCEUSAGE)))
    println("Web evidence fixture: http://127.0.0.1:$(HTTP.port(server))")
    flush(stdout)
    wait(server)
    close(control)
    close(registrations)
    wait(registrationtask)
    close(controller.runtime)
    rm(directory; recursive=true)
end

webevidence(ARGS[1]; port=parse(Int, get(ARGS, 2, "0")))
