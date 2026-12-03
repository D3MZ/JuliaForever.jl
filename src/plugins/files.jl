struct FileTools
    root::String
end

resolve(files::FileTools, path) = joinpath(files.root, path)

(files::FileTools)(request) = files(Val(request.operation); request.arguments...)

(files::FileTools)(::Val{:list}; path) = readdir(resolve(files, path))

function (files::FileTools)(::Val{:read}; path, start_line::Integer=1, end_line::Union{Integer,Nothing}=nothing)
    readtext(resolve(files, path), start_line, end_line)
end

readtext(path, start, stop) = readtext(path, start, stop, Val(isnothing(stop) && isone(start)))
readtext(path, start, stop, ::Val{true}) = read(path, String)
readtext(path, start, stop, ::Val{false}) = open(io -> join(lines(io, start, stop)), path)

lines(io, start) = Iterators.drop(eachline(io; keep=true), min(start - 1, typemax(Int)))
lines(io, start, ::Nothing) = lines(io, start)
lines(io, start, stop) = Iterators.take(lines(io, start), min(stop - start + 1, typemax(Int)))

function (files::FileTools)(::Val{:write}; path, content)
    target = resolve(files, path)
    mkpath(dirname(target))
    (; path, bytes=write(target, content))
end

paths(path) = (joinpath(directory, name) for (directory, _, names) in walkdir(path) for name in names)

function scan(file, root, text)
    path = relpath(file, root)
    ((; path, line, text=content) for (line, content) in enumerate(eachline(file)) if occursin(text, content))
end

function (files::FileTools)(::Val{:search}; path, text)
    [hit for file in Iterators.filter(isfile, paths(resolve(files, path))) for hit in scan(file, files.root, text)]
end
