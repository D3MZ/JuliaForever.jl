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

function readtext(path, start, stop, ::Val{false})
    open(path; lock=false) do input
        buffer = IOBuffer()
        skiplines!(buffer, input, start - 1)
        readtext(input, buffer, start, stop)
    end
end

lineindices(input, count) = Iterators.takewhile(_ -> !eof(input), 1:Int(min(count, typemax(Int))))

function skiplines!(buffer, input, count)
    for _ in lineindices(input, count)
        copyuntil(buffer, input, UInt8('\n'); keep=true)
        truncate(buffer, 0)
    end
    nothing
end

readtext(input, buffer, start, ::Nothing) = read(input, String)

function readtext(input, buffer, start, stop::Integer)
    for _ in lineindices(input, stop - start + 1)
        copyuntil(buffer, input, UInt8('\n'); keep=true)
    end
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
