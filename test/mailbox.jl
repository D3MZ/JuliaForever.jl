using Test
using .JuliaForever5: Mailbox, request

@testset "Channel-owned state" begin
    mailbox = Mailbox(Dict(:count => 0))
    tasks = map(1:64) do _
        Threads.@spawn request(mailbox) do state
            previous = state[:count]
            yield()
            state[:count] = previous + 1
        end
    end
    @test sort(fetch.(tasks)) == collect(1:64)
    @test request(state -> state[:count], mailbox) == 64
    @test request(_ -> nothing, mailbox) === nothing
    exception = ArgumentError("a returned exception is ordinary data")
    @test request(_ -> exception, mailbox) === exception
    @test_throws ArgumentError request(_ -> throw(ArgumentError("failed command")), mailbox)
    @test request(state -> state[:count], mailbox) == 64
    @test request(mailbox) do state
        request(other -> other === state, mailbox)
    end
    close(mailbox)
    @test !isopen(mailbox)
    @test_throws InvalidStateException request(identity, mailbox)
    @test close(mailbox) === nothing
end

@testset "Request scope and reentrant callbacks" begin
    context = Base.ScopedValues.ScopedValue(0)
    mailbox = Base.ScopedValues.with(context => -1) do
        Mailbox(nothing)
    end
    tasks = map(1:32) do value
        Threads.@spawn Base.ScopedValues.with(context => value) do
            request(mailbox) do _
                (context[], request(_ -> context[], mailbox))
            end
        end
    end
    @test fetch.(tasks) == [(value, value) for value in 1:32]
    @test request(_ -> context[], mailbox) == 0
    @test context[] == 0
    close(mailbox)
end

@testset "Close drains accepted requests" begin
    mailbox = Mailbox(Int[])
    started, release = Channel{Nothing}(1), Channel{Nothing}(1)
    active = Threads.@spawn request(mailbox) do state
        put!(started, nothing)
        take!(release)
        push!(state, 1)
        copy(state)
    end
    take!(started)
    pending = Threads.@spawn request(state -> copy(push!(state, 2)), mailbox)
    @test timedwait(() -> isready(mailbox.inbox), 5) == :ok
    shutdown = Threads.@spawn close(mailbox)
    @test timedwait(() -> !isopen(mailbox), 5) == :ok
    put!(release, nothing)
    @test fetch(active) == [1]
    @test fetch(pending) == [1, 2]
    @test fetch(shutdown) === nothing
    @test istaskdone(mailbox.owner)
end

@testset "Failure leaves queued requests serviceable" begin
    mailbox = Mailbox(Ref(0))
    started, release = Channel{Nothing}(1), Channel{Nothing}(1)
    active = Threads.@spawn try
        request(mailbox) do _
            put!(started, nothing)
            take!(release)
            error("failed while another request was queued")
        end
    catch exception
        exception
    end
    take!(started)
    pending = Threads.@spawn request(state -> (state[] += 1), mailbox)
    @test timedwait(() -> isready(mailbox.inbox), 5) == :ok
    put!(release, nothing)
    @test fetch(active) isa ErrorException
    @test fetch(pending) == 1
    close(mailbox)
end

@testset "Owner can close its own mailbox" begin
    mailbox = Mailbox(nothing)
    @test request(_ -> close(mailbox), mailbox) === nothing
    wait(mailbox.owner)
    @test !isopen(mailbox)
end

function orphanmailbox()
    mailbox = Mailbox(Ref(0))
    request(_ -> request(state -> (state[] += 1), mailbox), mailbox)
    (WeakRef(mailbox), mailbox.owner)
end

@testset "Idle owners release callbacks and finish on collection" begin
    weak, owner = orphanmailbox()
    @test timedwait(() -> (GC.gc(); weak.value === nothing && istaskdone(owner)), 5) == :ok
end
