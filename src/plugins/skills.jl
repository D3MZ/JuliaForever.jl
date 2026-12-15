struct Skill
    name::String
    path::String
    content::String
end

skillpaths(roots) = Tuple(joinpath(folder, "SKILL.md") for root in roots if isdir(root) for (folder, _, names) in walkdir(root; onerror=identity) if "SKILL.md" ∈ names)
skillname(path) = basename(dirname(path))
discoverskills(roots) = map(path -> Skill(skillname(path), path, read(path, String)), skillpaths(roots))
loadskills(request) = Tuple(skill for skill in discoverskills(request.roots) if skill.name ∈ request.selected)

struct Skills <: Component end
implementation(::Skills) = loadskills

skills(agent::Agent) = skills(get(agent.plugins, :skills, nothing), agent.settings.skills)
skills(::Nothing, options) = ()
skills(loader, options) = loader(options)

componentcategory(::Type{Skills}) = "Tools"
