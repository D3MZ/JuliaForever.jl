using Test

@testset "Ordered workspace panels" begin
    owner = (; panels=Pair{Symbol,Int}[])
    for entry in (:first => 1, :second => 2, :first => 3)
        @test JuliaForever5.setpanel!(owner, entry) === owner
    end
    @test owner.panels == [:first => 3, :second => 2]
    JuliaForever5.setpanel!(owner, :missing => nothing)
    @test length(owner.panels) == 2
    JuliaForever5.setpanel!(owner, :first => nothing)
    @test owner.panels == [:second => 2]
    JuliaForever5.setpanel!(owner, :second => nothing)
    @test isempty(owner.panels)
    JuliaForever5.setpanel!(owner, :missing => nothing)
    @test isempty(owner.panels)
end

@testset "Component discovery and snapshots" begin
    harness = JuliaForever5
    mktempdir() do root
        plugins = baseplugins(; root)
        @test plugins.policy isa harness.Policy
        @test plugins.provider isa harness.Provider
        @test plugins.files isa FileTools
        @test !haskey(plugins, :dictation)
        @test !haskey(plugins, :image_generation)
        @test length(harness.COMPONENTTYPES) == 27
        @test Set(keys(plugins)) == Set(name for (name, type) in pairs(harness.COMPONENTTYPES) if harness.componentdefault(type))
        settings = defaultsettings()
        agent = AgentSpec(merge(plugins, (; logging=identity)), settings)
        host = Host(agent)
        controller = ComponentController(host)
        original = pluginprofile(host.registry)
        disabled = setcomponent!(controller, :shell, false)
        @test !only(filter(entry -> entry.id == "shell", disabled.components)).enabled
        @test !haskey(hoststate(host).agent.settings.tools, :shell)
        @test original.plugins.shell isa ShellTools
        @test setcomponent!(controller, :shell, false).generation == disabled.generation
        enabled = setcomponent!(controller, :shell, true)
        @test only(filter(entry -> entry.id == "shell", enabled.components)).enabled
        @test hoststate(host).agent.settings.tools.shell === settings.tools.shell
        @test pluginprofile(host.registry).plugins.shell === original.plugins.shell
        @test_throws ArgumentError setcomponent!(controller, :provider, false)
        @test setcomponent!(controller, :compaction, false) isa NamedTuple
        @test pluginprofile(host.registry).plugins.compaction(:unused) == ()
        @test harness.interactions((; ordinary=identity)) == ()
        @test only(harness.interactions((; dictation=DraftAction("Dictate", identity)))).kind == "draft"
    end
    mktempdir() do directory
        path = joinpath(directory, "discoveryprobe.jl")
        write(path, "struct DiscoveryProbe <: Component end\n(::DiscoveryProbe)(value) = value\n")
        @test harness.loadcomponents(directory) == (path,)
        @test harness.loadcomponents(directory) == ()
        discovered = Base.invokelatest(harness.componenttypes, harness)
        @test haskey(discovered, :discoveryprobe)
        plugin = Base.invokelatest(harness.component, discovered.discoveryprobe, (; root=directory, directory))
        @test Base.invokelatest(plugin, :value) === :value
    end
end

@testset "Type declarations discover extension tools" begin
    mktempdir() do directory
        extensions = mkdir(joinpath(directory, "extensions"))
        write(joinpath(extensions, "typed_echo.jl"), """
            using JuliaForever5
            struct TypedEcho <: Component end
            (::TypedEcho)(request) = request.arguments.text
            JuliaForever5.componentname(::Type{TypedEcho}) = :typed_echo
            JuliaForever5.componenttools(::Type{TypedEcho}) = (
                typed_echo=ToolSpec(:typed_echo, "Return supplied text.", (; type="object"), arguments -> Invocation{:typed_echo}(:echo, arguments)),)
            """)
        profile = joinpath(directory, "profile.toml")
        write(profile, "[plugins]\nroots = [\"extensions\"]\n[codex]\nenabled = false\n")
        agent = AgentSpec(profile; root=directory)
        @test haskey(agent.plugins, :typed_echo)
        @test agent.settings.tools.typed_echo.owner === :typed_echo
        @test Base.invokelatest(agent.plugins.typed_echo, (; arguments=(text="discovered",))) == "discovered"
        controller = ComponentController(Host(agent))
        @test only(filter(entry -> entry.id == "typed_echo", componentcatalog(controller).components)).enabled
        setcomponent!(controller, :typed_echo, false)
        @test !haskey(hoststate(controller.host).agent.settings.tools, :typed_echo)
    end
end

@testset "Application command boundaries" begin
    harness = JuliaForever5
    @test harness.appprint("fixture", IOBuffer()) == 0
    @test harness.appprint("fixture", IOBuffer(), 2) == 2
    @test harness.lastargument(:protocol, (; model="changed")) == (; model="changed")
    mktempdir() do directory
        path = joinpath(directory, "preferences.toml")
        saved = harness.saveapppreferences(path, :chat, (; model=(model="fixture",)))
        @test saved.models.chat.model == "fixture"
        @test harness.loadpreferences(path) == saved
    end
end
