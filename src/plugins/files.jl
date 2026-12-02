struct FileTools
    root::String
end

(files::FileTools)(request) = fileoperation(files.root, Val(request.operation), request.arguments)
fileoperation(root, ::Val{:list}, arguments) = readdir(joinpath(root, arguments.path))

function fileoperation(root, ::Val{:read}, arguments)
    path = joinpath(root, arguments.path)
    has_start = hasproperty(arguments, :start_line)
    has_end = hasproperty(arguments, :end_line)
    has_start || has_end || return read(path, String)

    start_line = has_start ? arguments.start_line : 1
    end_line = has_end ? arguments.end_line : nothing
    start_line isa Integer && !(start_line isa Bool) && start_line > 0 ||
        throw(ArgumentError("start_line must be a positive integer"))
    if has_end
        end_line isa Integer && !(end_line isa Bool) && end_line >= start_line ||
            throw(ArgumentError("end_line must be an integer at least start_line"))
    end

    open(path) do io
        output = IOBuffer()
        for (index, line) in enumerate(eachline(io; keep=true))
            index < start_line && continue
            write(output, line)
            has_end && index == end_line && break
        end
        String(take!(output))
    end
end

function fileoperation(root, ::Val{:write}, arguments)
    path = joinpath(root, arguments.path)
    mkpath(dirname(path))
    write(path, arguments.content)
    (; path=arguments.path, bytes=ncodeunits(arguments.content))
end

function fileoperation(root, ::Val{:search}, arguments)
    directory = joinpath(root, arguments.path)
    [(path=relpath(joinpath(folder, name), root), line=index, text=line) for (folder, _, names) in walkdir(directory) for name in names for (index, line) in enumerate(eachline(joinpath(folder, name))) if occursin(arguments.text, line)]
end
