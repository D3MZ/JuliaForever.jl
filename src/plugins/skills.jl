struct Skill
    name::String
    path::String
    content::String
end

skillpaths(roots) = Tuple(joinpath(folder, "SKILL.md") for root in roots if isdir(root) for (folder, _, names) in walkdir(root; onerror=identity) if "SKILL.md" ∈ names)
skillname(path) = basename(dirname(path))
discoverskills(roots) = map(path -> Skill(skillname(path), path, read(path, String)), skillpaths(roots))
loadskills(request) = Tuple(skill for skill in discoverskills(request.roots) if skill.name ∈ request.selected)

function skillchoices(options)
    paths = skillpaths(options.roots)
    names = Set(skillname(path) for path in paths)
    selected = Set{String}(options.selected)
    message = isempty(names) ? "No skills found. Set Skill roots first." : ""
    (; names=sort!(collect(union(names, selected))), selected, message)
end

struct Skills <: Component end
implementation(::Skills) = loadskills

skills(agent::Agent) = skills(get(agent.plugins, :skills, nothing), agent.settings.skills)
skills(::Nothing, options) = ()
skills(loader, options) = loader(options)

componentcategory(::Type{Skills}) = "Tools"
