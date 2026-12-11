struct Local end

struct Remote
    worker::Int
end

struct Scheduler{E}
    executor::E
end

struct Dependency{H}
    handle::H
end

Base.fetch(dependency::Dependency) = fetch(dependency.handle)
Base.wait(dependency::Dependency) = wait(dependency.handle)
resolve(value) = value
resolve(dependency::Dependency) = fetch(dependency)

struct Job{F,A,D}
    operation::F
    arguments::A
    after::D

    Job{F,A,D}(operation, arguments, after) where {F,A,D} = new{F,A,D}(operation, arguments, after)
end

function Job(operation, arguments...; after=())
    dependencies = snapshot(after)
    Job{typeof(operation),typeof(arguments),typeof(dependencies)}(operation, arguments, dependencies)
end

snapshot(after::Tuple) = after
snapshot(after::AbstractVector) = copy(after)

function Base.run(job::Job)
    foreach(wait, job.after)
    job.operation(map(resolve, job.arguments)...)
end

submit(scheduler::Scheduler, job::Job) = submit(scheduler.executor, job)
submit(::Local, job::Job) = Threads.@spawn run(job)
