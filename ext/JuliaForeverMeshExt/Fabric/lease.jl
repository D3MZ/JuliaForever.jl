mutable struct Lease{H}
    handle::H
    isopen::Bool
end

Lease(path::AbstractString) = Lease(abspath(path), Val(Sys.iswindows()))

function Lease(path, ::Val{false})
    handle = open(path, "a+")
    try
        Base.systemerror("flock", ccall(:flock, Cint, (Cint, Cint), fd(handle), 0x6) != 0)
        lease = Lease(handle, true)
        finalizer(close, lease)
        lease
    catch
        close(handle)
        rethrow()
    end
end

@static Sys.iswindows() && function Lease(path, ::Val{true})
    wide = transcode(UInt16, path * '\0')
    handle = ccall((:CreateFileW, "kernel32"), stdcall, Ptr{Cvoid},
        (Ptr{UInt16}, UInt32, UInt32, Ptr{Cvoid}, UInt32, UInt32, Ptr{Cvoid}), wide, UInt32(0xc0000000), UInt32(0), C_NULL, UInt32(4), UInt32(0x80), C_NULL)
    Base.windowserror("CreateFileW", handle == Ptr{Cvoid}(typemax(UInt)))
    lease = Lease(handle, true)
    finalizer(close, lease)
    lease
end

release(handle::IOStream) = close(handle)
@static Sys.iswindows() && function release(handle::Ptr{Cvoid})
    result = ccall((:CloseHandle, "kernel32"), stdcall, Cint, (Ptr{Cvoid},), handle)
    Base.windowserror("CloseHandle", result == 0)
    handle
end

function Base.close(lease::Lease)
    if lease.isopen
        lease.isopen = false
        release(lease.handle)
    end
    lease
end
