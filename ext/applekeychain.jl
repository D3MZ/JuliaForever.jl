struct AppleKeychain
    service::String
    path::Union{Nothing,String}
end

backend(::Val{:Darwin}) = AppleKeychain("org.juliaforever.credentials", nothing)

const SECURITY = "/System/Library/Frameworks/Security.framework/Security"
const CORE_FOUNDATION = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
const KEYCHAIN_LOCK = ReentrantLock()
const SEC_SUCCESS = Int32(0)
const SEC_NOT_FOUND = Int32(-25300)
const SEC_DUPLICATE = Int32(-25299)

release(ref) = ccall((:CFRelease, CORE_FOUNDATION), Cvoid, (Ptr{Cvoid},), ref)
interactionallowed(allowed) = ccall((:SecKeychainSetUserInteractionAllowed, SECURITY), Int32, (UInt8,), allowed)
function openkeychain(ref, ::Nothing)
    ccall((:SecKeychainCopyDefault, SECURITY), Int32, (Ref{Ptr{Cvoid}},), ref)
end
function openkeychain(ref, path)
    ccall((:SecKeychainOpen, SECURITY), Int32, (Cstring, Ref{Ptr{Cvoid}}), path, ref)
end

function secured(f, vault::AppleKeychain)
    lock(KEYCHAIN_LOCK) do
        previous = Ref{UInt8}()
        status = ccall((:SecKeychainGetUserInteractionAllowed, SECURITY), Int32, (Ref{UInt8},), previous)
        status == SEC_SUCCESS || return :unavailable
        interactionallowed(0) == SEC_SUCCESS || return :unavailable
        try
            ref = Ref{Ptr{Cvoid}}(C_NULL)
            openkeychain(ref, vault.path) == SEC_SUCCESS || return :unavailable
            try
                f(ref[])
            finally
                release(ref[])
            end
        finally
            interactionallowed(previous[])
        end
    end
end

function store(vault::AppleKeychain, name, bytes)
    secured(vault) do ref
        status = ccall((:SecKeychainAddGenericPassword, SECURITY), Int32,
            (Ptr{Cvoid}, UInt32, Ptr{UInt8}, UInt32, Ptr{UInt8}, UInt32, Ptr{UInt8}, Ptr{Cvoid}),
            ref, ncodeunits(vault.service), vault.service, ncodeunits(name), name, length(bytes), bytes, C_NULL)
        status == SEC_SUCCESS ? :saved : status == SEC_DUPLICATE ? :exists : :unavailable
    end
end

function readsecret(vault::AppleKeychain, name)
    secured(vault) do ref
        size = Ref{UInt32}(0)
        data = Ref{Ptr{UInt8}}(C_NULL)
        status = ccall((:SecKeychainFindGenericPassword, SECURITY), Int32,
            (Ptr{Cvoid}, UInt32, Ptr{UInt8}, UInt32, Ptr{UInt8}, Ref{UInt32}, Ref{Ptr{UInt8}}, Ptr{Cvoid}),
            ref, ncodeunits(vault.service), vault.service, ncodeunits(name), name, size, data, C_NULL)
        if status == SEC_SUCCESS
            try
                copy(unsafe_wrap(Vector{UInt8}, data[], Int(size[])))
            finally
                ccall((:SecKeychainItemFreeContent, SECURITY), Int32, (Ptr{Cvoid}, Ptr{Cvoid}), C_NULL, data[])
            end
        else
            status == SEC_NOT_FOUND ? :missing : :unavailable
        end
    end
end

function forget(vault::AppleKeychain, name)
    secured(vault) do ref
        item = Ref{Ptr{Cvoid}}(C_NULL)
        status = ccall((:SecKeychainFindGenericPassword, SECURITY), Int32,
            (Ptr{Cvoid}, UInt32, Ptr{UInt8}, UInt32, Ptr{UInt8}, Ptr{Cvoid}, Ptr{Cvoid}, Ref{Ptr{Cvoid}}),
            ref, ncodeunits(vault.service), vault.service, ncodeunits(name), name, C_NULL, C_NULL, item)
        if status == SEC_SUCCESS
            try
                status = ccall((:SecKeychainItemDelete, SECURITY), Int32, (Ptr{Cvoid},), item[])
            finally
                release(item[])
            end
        end
        status == SEC_SUCCESS ? :removed : status == SEC_NOT_FOUND ? :missing : :unavailable
    end
end
