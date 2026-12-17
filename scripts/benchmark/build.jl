using Pkg

root = normpath(joinpath(@__DIR__, "..", ".."))
destination = abspath(get(ARGS, 1, joinpath(root, "build", "juliaforever")))
repository = get(ARGS, 2, root)
revision = get(ARGS, 3, "HEAD")
mktempdir() do staging
    app = joinpath(staging, "app")
    mkpath(app)
    for name in ("Project.toml", "src", "ext", "AGENTS.md")
        cp(joinpath(root, name), joinpath(app, name))
    end
    run(pipeline(`git -C $repository rev-list $revision`; stdout=joinpath(app, "commits")))
    manifest = joinpath(root, "Manifest.toml")
    isfile(manifest) && cp(manifest, joinpath(app, "Manifest.toml"))
    # PackageCompiler records the notebook workload in its own trace, not the staging package cache.
    preferences = joinpath(app, "LocalPreferences.toml")
    write(preferences, "[JuliaForever]\nprecompile_workload = false\n")
    Pkg.activate(app)
    Pkg.instantiate(; allow_autoprecomp=false)
    compiler = joinpath(staging, "compiler")
    Pkg.activate(compiler)
    Pkg.add(Pkg.PackageSpec(name="PackageCompiler", version="2.4.5"))

    compile = """
        using PackageCompiler
        @info "App compiler" julia=VERSION compiler=Base.pkgversion(PackageCompiler)
        PackageCompiler.create_app(ARGS[1], ARGS[2];
            executables=["juliaforever" => "julia_main"],
            incremental=false, cpu_target=get(ENV, "JF_CPU_TARGET", "native"), compress_sysimage=false,
            precompile_execution_file=ARGS[3], force=true)
        """
    precompile = joinpath(@__DIR__, "precompile.jl")
    run(`$(Base.julia_cmd()) --startup-file=no --project=$compiler -e $compile $app $destination $precompile`)
    rm(preferences)
    cp(app, joinpath(destination, "share", "source"))
end
