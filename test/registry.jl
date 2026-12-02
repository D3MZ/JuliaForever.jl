@testset "Cordis plugin publication and retirement" begin
    registry = PluginRegistry()
    @test pluginprofile(registry) == (plugins=(;), generation=0)
    initial = updateplugins!(registry, (left=Returns(1), right=Returns(2)))
    @test updateplugins!(registry, initial.plugins; remove=(:missing,)) === initial
    context = Cordis.Context(registry.runtime)

    next = updateplugins!(registry, (new=Returns(3), left=Returns(4)); remove=(:left, :right))
    @test next.generation == initial.generation + 1
    @test keys(next.plugins) == (:left, :new)
    @test Cordis.lookup(context, :left) === next.plugins.left
    @test_throws KeyError Cordis.lookup(context, :right)
    @test pluginvalues(registry, (:new, :left)) == (new=next.plugins.new, left=next.plugins.left)
    @test initial.plugins.left() == 1
    @test updateplugins!(registry; remove=keys(next.plugins)).plugins === (;)
    @test isempty(Cordis.active(registry.runtime))
end

mutable struct ComparablePlugin
    value::Int
end

(plugin::ComparablePlugin)() = plugin.value
Base.:(==)(left::ComparablePlugin, right::ComparablePlugin) = left.value == right.value

@testset "Reconciliation keeps unchanged fibers and compares callbacks by identity" begin
    original, replacement = ComparablePlugin(1), ComparablePlugin(1)
    registry = PluginRegistry((left=original, right=Returns(2)))
    before = pluginprofile(registry)
    fibers = Dict(fiber.id => fiber for fiber in Cordis.active(registry.runtime))

    @test original == replacement
    @test updateplugins!(registry, (; left=original)) === before
    after = updateplugins!(registry, (; left=replacement))
    active = Dict(fiber.id => fiber for fiber in Cordis.active(registry.runtime))
    @test after.generation == before.generation + 1
    @test after.plugins.left === replacement
    @test active[:left] !== fibers[:left]
    @test active[:right] === fibers[:right]
    @test before.plugins.left === original
end

@testset "Installing an agent reconciles its complete profile" begin
    left, right, extra = Returns(1), Returns(2), Returns(3)
    host = Host(AgentSpec((; left, right, extra), (;)))
    profile = pluginprofile(host.registry)
    agent = AgentSpec((; right, left), (turns=4,))

    @test install!(host, agent) === agent
    after = pluginprofile(host.registry)
    @test after.generation == profile.generation + 1
    @test after.plugins === (; left, right)
    @test hoststate(host).agent.plugins === after.plugins
    @test hoststate(host).agent.settings === agent.settings
    @test_throws KeyError Cordis.lookup(Cordis.Context(host.registry.runtime), :extra)

    install!(host, AgentSpec(agent.plugins, (turns=5,)))
    @test pluginprofile(host.registry) === after
    @test hoststate(host).agent.settings.turns == 5
    close(host.events)
end
