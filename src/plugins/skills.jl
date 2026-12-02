struct Skill
    name::String
    path::String
    content::String
end

skillpaths(roots) = Tuple(joinpath(folder, "SKILL.md") for root in roots for (folder, _, names) in walkdir(root) if "SKILL.md" ∈ names)
discoverskills(roots) = map(path -> Skill(basename(dirname(path)), path, read(path, String)), skillpaths(roots))
loadskills(request) = Tuple(skill for skill in discoverskills(request.roots) if skill.name ∈ request.selected)
