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
end
