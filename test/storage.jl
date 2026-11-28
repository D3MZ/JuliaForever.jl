module JournalReadGate
    using Serialization
    struct Value end
    const started = Channel{Bool}(1)
    const release = Channel{Bool}(1)
    Serialization.serialize(serializer::AbstractSerializer, ::Value) = Serialization.serialize_type(serializer, Value)
    Serialization.deserialize(serializer::AbstractSerializer, ::Type{Value}) = (put!(started, true); take!(release); Value())
end

@testset "A journal load holds only its own session" begin
    mktempdir() do directory
        journal = Journal(directory)
        journal(:append, Commit(:slow, Session(:slow), (UserMessage(JournalReadGate.Value()),)))
        slow = Threads.@spawn journal(:load, :slow)
        bind(JournalReadGate.started, slow)
        take!(JournalReadGate.started)
        fast = Threads.@spawn begin
            journal(:append, Commit(:fast, Session(:fast), (UserMessage("independent"),)))
            restore(journal(:load, :fast))
        end
        @test timedwait(() -> istaskdone(fast), 5) === :ok
        @test !istaskdone(slow)
        put!(JournalReadGate.release, true)
        @test only(fetch(fast).history).content == "independent"
        @test only(restore(fetch(slow)).history).content isa JournalReadGate.Value
    end
end
