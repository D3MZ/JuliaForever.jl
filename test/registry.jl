@testset "Registry updates publish one callback profile" begin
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
    @test updateplugins!(registry; remove=keys(next.plugins)).plugins === (;)
end

mutable struct ComparablePlugin
    value::Int
end

(plugin::ComparablePlugin)() = plugin.value
Base.:(==)(left::ComparablePlugin, right::ComparablePlugin) = left.value == right.value

@testset "Registry compares callbacks by identity" begin
    original, replacement = ComparablePlugin(1), ComparablePlugin(1)
    @test isequal(original, replacement)
    registry = PluginRegistry((; callback=original))
    @test updateplugins!(registry, (; callback=replacement)).plugins.callback === replacement
end

@testset "Installing an agent reconciles its complete profile" begin
    left, right, extra = Returns(1), Returns(2), Returns(3)
    host = Host(AgentSpec((; left, right, extra), (;)))
    profile = pluginprofile(host.registry)
    agent = AgentSpec((; right, left), (turns=4,))

    install!(host, agent)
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
