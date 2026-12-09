# Build the same terminal application for local installation and benchmarks.
using Pkg

root = normpath(joinpath(@__DIR__, "..", ".."))
destination = abspath(get(ARGS, 1, joinpath(root, "build", "juliaforever")))
mktempdir() do staging
    app = joinpath(staging, "app")
    mkpath(app)
    for name in ("Project.toml", "src", "ext", "bin", "skills")
        cp(joinpath(root, name), joinpath(app, name))
    end
    manifest = joinpath(root, "Manifest.toml")
    isfile(manifest) && cp(manifest, joinpath(app, "Manifest.toml"))
    Pkg.activate(app)
    Pkg.instantiate()
    compiler = joinpath(staging, "compiler")
    Pkg.activate(compiler)
    Pkg.add(Pkg.PackageSpec(name="PackageCompiler", version="2.4.5"))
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
