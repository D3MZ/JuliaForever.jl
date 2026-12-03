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
readtext(path, start, stop, ::Val{false}) = open(io -> readtext(io, start, stop), path; lock=false)

function readtext(input::IO, start, stop)
    buffer = IOBuffer()
    skiplines!(input, buffer, start - 1)
    readtext(input, truncate(buffer, 0), start, stop)
end

lineindices(input, count) = Iterators.takewhile(_ -> !eof(input), 1:Int(min(count, typemax(Int))))
skiplines!(input, buffer, count) = foreach(_ -> copyline(truncate(buffer, 0), input; keep=true), lineindices(input, count))

readtext(input, buffer, start, ::Nothing) = read(input, String)

function readtext(input, buffer, start, stop::Integer)
    foreach(_ -> copyline(buffer, input; keep=true), lineindices(input, stop - start + 1))
    takestring!(buffer)
end

function (files::FileTools)(::Val{:write}; path, content)
    target = resolve(files, path)
    mkpath(dirname(target))
    (; path, bytes=write(target, content))
end

paths(path) = (joinpath(directory, name) for (directory, _, names) in walkdir(path) for name in names)

function (files::FileTools)(::Val{:search}; path, text)
    results = @NamedTuple{path::String, line::Int, text::String}[]
    foreach(file -> scan!(results, files.root, file, text), Iterators.filter(isfile, paths(resolve(files, path))))
    results
end

function scan!(results, root, file, text)
    open(file; lock=false) do io
        hits = Iterators.filter(hit -> occursin(text, last(hit)), enumerate(eachline(io)))
        search!(results, root, file, Iterators.peel(hits))
    end
end

search!(results, root, file, ::Nothing) = nothing

function search!(results, root, file, matches::Tuple)
    hit, remaining = matches
    path = relpath(file, root)
    push!(results, result(path, hit))
    foreach(hit -> push!(results, result(path, hit)), remaining)
end

result(path, (line, text)) = (; path, line, text)
