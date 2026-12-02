@testset "File read tool" begin
    tool = basetools().read
    schema = tool.parameters
    @test schema.required == ("path",)
    @test schema.properties.path.type == "string"
    @test schema.properties.start_line.type == "integer"
    @test schema.properties.end_line.type == "integer"

    mktempdir() do root
        content = "first\r\n\r\nthird λ\nlast"
        write(joinpath(root, "sample.txt"), content)
        write(joinpath(root, "empty.txt"), "")
        files = FileTools(root)
        readfile(; path="sample.txt", bounds...) = files(tool.plan((; path, bounds...)))

        @test readfile() == content
        @test readfile(end_line=1) == "first\r\n"
        @test readfile(start_line=2, end_line=3) == "\r\nthird λ\n"
        @test readfile(start_line=3) == "third λ\nlast"
        @test readfile(start_line=4, end_line=4) == "last"
        @test readfile(start_line=2, end_line=100) == "\r\nthird λ\nlast"
        @test readfile(start_line=5) == ""
        @test readfile(path="empty.txt", start_line=1, end_line=1) == ""

        @test_throws ArgumentError readfile(start_line=0)
        @test_throws ArgumentError readfile(end_line=-1)
        @test_throws ArgumentError readfile(start_line=3, end_line=2)
        @test_throws ArgumentError readfile(start_line=1.5)
        @test_throws ArgumentError readfile(end_line=true)
    end
end
