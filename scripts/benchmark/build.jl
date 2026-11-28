# Build the actual terminal entry point without changing the plugin or kernel.
using Pkg

root = normpath(joinpath(@__DIR__, "..", ".."))
destination = abspath(get(ARGS, 1, joinpath(root, "build", "juliaforever")))
mktempdir() do staging
    app = joinpath(staging, "app")
    mkpath(app)
    for name in ("Project.toml", "src", "bin", "skills")
        cp(joinpath(root, name), joinpath(app, name))
    end
    manifest = joinpath(root, "Manifest.toml")
    isfile(manifest) && cp(manifest, joinpath(app, "Manifest.toml"))
    launcher = readlines(joinpath(app, "bin", "juliaforever.jl"))
    @assert first(launcher) == "using JuliaForever5" "Update the app staging adapter to match the current launcher."
    entry = join(launcher[2:end], "\n")
    version = Pkg.TOML.parsefile(joinpath(app, "Project.toml"))["version"]
    source = joinpath(app, "src", "JuliaForever5.jl")
    moduletext = read(source, String)
    @assert endswith(moduletext, "end\n")
    write(source, chop(moduletext; tail=4), """
    function julia_main()::Cint
        if ARGS == ["--version"]
            println($(repr(version)))
            return 0
        end
        $entry
        return 0
    end

    end
    """)
    Pkg.activate(app)
    Pkg.instantiate()
    compiler = joinpath(staging, "compiler")
    Pkg.activate(compiler)
    Pkg.add("PackageCompiler")
    # Julia 1.13 global bindings obey world age. Import and invoke the
    # compiler at top level in a fresh process, not inside the staging closure.
    compile = """
        using PackageCompiler
        @info "App compiler" julia=VERSION compiler=Base.pkgversion(PackageCompiler)
        PackageCompiler.create_app(ARGS[1], ARGS[2];
            executables=["juliaforever" => "julia_main"],
            incremental=false, cpu_target="native", compress_sysimage=true,
            precompile_execution_file=ARGS[3], force=true)
        """
    precompile = joinpath(@__DIR__, "precompile.jl")
    run(`$(Base.julia_cmd()) --startup-file=no --project=$compiler -e $compile $app $destination $precompile`)
end
