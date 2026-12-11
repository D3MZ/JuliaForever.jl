module JuliaForeverDistributedExt

using JuliaForever: Job, Remote, resolve
import JuliaForever: submit
import Distributed

function submit(remote::Remote, job::Job)
    Threads.@spawn begin
        foreach(wait, job.after)
        Distributed.remotecall_fetch(job.operation, remote.worker, map(resolve, job.arguments)...)
    end
end

function submit(pool::Distributed.AbstractWorkerPool, job::Job)
    Threads.@spawn begin
        foreach(wait, job.after)
        Distributed.remotecall_fetch(job.operation, pool, map(resolve, job.arguments)...)
    end
end

end
