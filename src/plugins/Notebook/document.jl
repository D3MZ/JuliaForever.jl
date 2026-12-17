# The wire address is (operation or journal entry, Unicode scalar offset).
# Wrapping, UTF-16 indices and terminal cells never enter the edit log.
const PARAGRAPH = '\u2029'

struct Address
    run::String
    index::Int
end

function Base.parse(::Type{Address}, id)
    if isempty(id)
        Address("", 1)
    else
        run, offset = rsplit(id, ':'; limit=2)
        Address(run, parse(Int, offset) + 1)
    end
end

Base.string(a::Address) = isempty(a.run) ? "" : string(a.run, ':', a.index - 1)

mutable struct Letter
    const address::Address
    const char::Char
    const clock::Int
    const source::Union{Nothing,NotebookEntry}
    child::Union{Nothing,Letter}
    sibling::Union{Nothing,Letter}
    deleted::Int
    row::Int
    column::Int
end

Letter(id, char, clock, source=nothing) = Letter(id, char, clock, source, nothing, nothing, 0, 1, 0)
isagent(letter::Letter) = !isnothing(letter.source) && letter.source.agent
glyph(letter) = letter.char == PARAGRAPH ? '\n' : letter.char
location(letter) = (letter.row, letter.column)

mutable struct PassageRow
    const head::Letter
    const anchors::Vector{Letter}
    const chars::Vector{Letter}
    prompt::String
    depth::Int
    revision::Int
    changed::Int
end

PassageRow(head) = PassageRow(head, Letter[], Letter[], "", 0, 0, 0)
Base.length(row::PassageRow) = length(row.chars)
Base.getindex(row::PassageRow, column::Int) = iszero(column) ? row.head : row.chars[column]
spelling(row, columns=eachindex(row.chars)) = String([row.chars[i].char for i in columns])

struct Insertion
    client::Union{Nothing,UUID}
    added::Vector{Letter}
    erase::Vector{String}
end

mutable struct Page
    const root::Letter
    const entries::Vector{Vector{Letter}}
    const turns::Dict{String,Letter}
    const origins::Dict{String,PassageRow}
    const boundaries::Dict{UUID,Letter}
    const insertions::Dict{String,Insertion}
    const rows::Vector{PassageRow}
    clock::Int
    version::Int
end

function Page()
    root = Letter(Address("", 1), '\0', 0)
    insertions = Dict("" => Insertion(nothing, [root], String[]))
    Page(root, Vector{Letter}[], Dict{String,Letter}(), Dict{String,PassageRow}(), Dict{UUID,Letter}(), insertions, [PassageRow(root)], 0, 0)
end

Base.getindex(page::Page, a::Address) = page.insertions[a.run].added[a.index]
Base.getindex(page::Page, id::AbstractString) = page[parse(Address, id)]
Base.haskey(page::Page, edit::Inscription) = haskey(page.insertions, string(edit.id))

function Base.get(page::Page, a::Address, default)
    run = get(page.insertions, a.run, nothing)
    isnothing(run) ? default : run.added[a.index]
end

visible(page::Page, letter::Letter) = iszero(letter.deleted) ? letter : anchored(page, location(letter)...)

function anchored(page, row, column)
    passage = page.rows[row]
    letter = passage[column]
    if length(passage.anchors) > 0
        index = findlast(anchor -> anchor.column == column, passage.anchors)
        isnothing(index) ? letter : passage.anchors[index]
    else
        letter
    end
end

# Store one dictionary key per run. Materialize wire addresses only for edits
# and cursor changes, never for the whole journal or every glyph in a paste.
letters(id, text, clock, source=nothing) = [Letter(Address(id, i), char, clock, source) for (i, char) in enumerate(text)]

function register!(page::Page, entries)
    count = length(page.entries)
    for entry in entries
        if !haskey(page.insertions, entry.id)
            text = string(PARAGRAPH, entry.text, PARAGRAPH)
            added = letters(entry.id, text, 0, entry)
            page.insertions[entry.id] = Insertion(nothing, added, String[])
            push!(page.entries, added)
        end
    end
    count != length(page.entries)
end

# Newer siblings precede older ones, with identical tie breaking on every replica.
function attach!(parent::Letter, letter::Letter)
    previous, next = nothing, parent.child
    while !isnothing(next) && (next.clock, next.address.run) > (letter.clock, letter.address.run)
        previous, next = next, next.sibling
    end
    letter.sibling = next
    if isnothing(previous)
        parent.child = letter
    else
        previous.sibling = letter
    end
end

# A full insertion has a UUID address. Only a partial range needs scalar
# addresses. Undoing a paste therefore costs one address, not one per glyph.
targets(page, id) = occursin(':', id) ? (page[id],) : page.insertions[id].added

function mark!(page, ids, delta)
    for id in ids, letter in targets(page, id)
        letter.deleted += delta
    end
end

function apply!(page::Page, edit::Inscription)
    parent = page[edit.after]
    mark!(page, edit.erase, 1)
    isnothing(edit.restore) || mark!(page, page.insertions[string(edit.restore)].erase, -1)
    if !isempty(edit.turn)
        if startswith(edit.turn, "before:")
            page.turns[chopprefix(edit.turn, "before:")] = parent
        else
            page.turns[edit.turn] = page.boundaries[edit.client]
        end
    end
    id = string(edit.id)
    added = letters(id, edit.text, edit.clock)
    for letter in added
        attach!(parent, letter)
        letter.char == PARAGRAPH && (page.boundaries[edit.client] = letter)
        parent = letter
    end
    page.insertions[id] = Insertion(edit.client, added, edit.erase)
    page.clock = max(page.clock, edit.clock)
    added
end

function place!(rows, letter)
    if iszero(letter.deleted)
        if letter.char == PARAGRAPH
            push!(rows, PassageRow(letter))
        else
            push!(last(rows).chars, letter)
        end
    end
    letter.row = length(rows)
    letter.column = length(last(rows))
end

# Walk iteratively: a single paste can be hundreds of thousands of nodes deep.
# A bound answer opens just before its submission break, closing on that break.
function layout!(page::Page)
    rows = empty!(page.rows)
    push!(rows, PassageRow(page.root))
    replies = Dict(anchor => Letter[] for anchor in values(page.turns))
    origins = empty!(page.origins)
    stack = Letter[page.root]
    for entry in Iterators.reverse(page.entries)
        source = first(entry).source
        anchor = get(page.turns, source.turn, nothing)
        if isnothing(anchor)
            append!(stack, Iterators.reverse(entry))
        elseif source.agent
            append!(replies[anchor], Iterators.reverse(@view entry[1:end-1]))
        end
    end
    prompts = Dict(anchor => turn for (turn, anchor) in page.turns)
    while !isempty(stack)
        letter = pop!(stack)
        if haskey(replies, letter)
            row = last(rows)
            row.prompt = prompts[letter]
            origins[row.prompt] = row
            push!(stack, letter)
            append!(stack, pop!(replies, letter))
        else
            source = letter.source
            if letter === page.root || (!isnothing(source) && letter.address.index == 1 && !haskey(page.turns, source.turn))
                push!(last(rows).anchors, letter)
                letter.row, letter.column = length(rows), length(last(rows))
            else
                place!(rows, letter)
                if !isnothing(source) && source.agent && haskey(origins, source.turn)
                    parent = origins[source.turn]
                    last(rows).depth = parent.depth + (!isempty(parent.chars) && isagent(first(parent.chars)))
                end
            end
            isnothing(letter.sibling) || push!(stack, letter.sibling)
            isnothing(letter.child) || push!(stack, letter.child)
        end
    end
    page.version += 1
    page
end

function mergepage!(page, entries, edits)
    changed = register!(page, entries)
    for edit in edits
        if !haskey(page, edit)
            parent = page[edit.after]
            if !changed && isempty(edit.erase) && edit.clock > page.clock
                record!(page, edit, parent, parent)
            else
                apply!(page, edit)
                changed = true
            end
        end
    end
    changed && layout!(page)
    page
end

function record!(page::Page, edit, left, right)
    added = apply!(page, edit)
    row = page.rows[left.row]
    # Local edits have the highest observed Lamport time. Their entire run
    # occupies the selected interval; only this paragraph's suffix moves.
    if left.row == right.row && isnothing(edit.restore) && !occursin(PARAGRAPH, edit.text) && iszero(left.deleted) && isempty(edit.turn) && all(a -> iszero(a.column), row.anchors)
        removed = left.column+1:right.column
        for i in removed
            row[i].column = left.column + length(added)
        end
        splice!(row.chars, removed, added)
        for i in left.column+1:length(row)
            letter = row.chars[i]
            letter.row, letter.column = left.row, i
        end
        row.changed = left.column
        row.revision += 1
        page.version += 1
    else
        layout!(page)
    end
    isempty(added) ? left : last(added)
end
