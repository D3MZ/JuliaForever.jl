const FigureRows = Vector{Pair{UnitRange{Int},Union{TerminalFigure,GalleryFigure}}}

mutable struct Typeset
    revision::Int
    rich::Bool
    lines::Vector{Vector{Span}}
    offsets::Vector{Vector{Int}}
    figures::FigureRows
end
Typeset(row) = Typeset(row.revision, false, Vector{Span}[], Vector{Int}[], FigureRows())

struct Paper
    lines::Vector{Vector{Span}}
    ranges::Vector{UnitRange{Int}}
    offsets::Vector{Vector{Int}}
    figures::FigureRows
    buttons::Vector{Pair{Int,ActivityButton}}
    running::Vector{Int}
end
Paper() = Paper(Vector{Span}[], UnitRange{Int}[], Vector{Int}[], FigureRows(), Pair{Int,ActivityButton}[], Int[])

mutable struct TerminalTranscript
    key::Union{Nothing,Tuple{Symbol,Int,Theme,Tachikoma.GraphicsProtocol,Int,Int}}
    version::Int
    refresh::Bool
    const paper::Paper
    const blocks::IdDict{PassageRow,Typeset}
    const thumbnails::Dict{UUID,Union{Task,VisualThumbnail}}
end

TerminalTranscript() = TerminalTranscript(nothing, -1, false, Paper(), IdDict{PassageRow,Typeset}(), Dict{UUID,Union{Task,VisualThumbnail}}())
invalidate!(cache::TerminalTranscript, id) = cache.version = -1
Base.empty!(cache::TerminalTranscript) = (empty!(cache.blocks); cache.version = -1; cache)

function Base.empty!(paper::Paper)
    empty!(paper.lines)
    empty!(paper.ranges)
    empty!(paper.offsets)
    empty!(paper.figures)
    empty!(paper.buttons)
    empty!(paper.running)
    paper
end

# The last offset is the insertion point after the final glyph. Wide cells
# share one address and a grapheme's combining marks stay on the same line.
function wordwidth(row, column, width)
    cells = 0
    while column < length(row) && !isspace(row[column+1].char) && cells <= width
        column += 1
        cells += textwidth(row[column].char)
    end
    cells
end

writing(agent) = tstyle(agent ? :text_bright : :text)

function literal!(block, row, width, column=0)
    indent = min(max(0, width - 2), 2row.depth + 2)
    inset = repeat(" ", indent)
    agent = !isempty(row.chars) && isagent(first(row.chars))
    prefix = agent && indent >= 2 ? repeat(" ", indent-2) * "│ " : inset
    function start!(column)
        push!(block.lines, [Span(prefix, tstyle(:text_dim))])
        push!(block.offsets, fill(column, indent+1))
    end
    start!(column)
    output = IOBuffer()
    style = writing(agent)
    function finish!()
        iszero(position(output)) || push!(last(block.lines), Span(String(take!(output)), style))
    end
    for glyph in Base.Unicode.graphemes(spelling(row, column+1:length(row)))
        size = textwidth(glyph)
        newline = glyph == "\n"
        startword = column > 0 && isspace(row[column].char) && !isspace(first(glyph))
        word = startword ? wordwidth(row, column, width-indent) : size
        needed = word > width-indent ? size : word
        used = length(last(block.offsets)) - 1
        if newline || (used > indent && used + needed > width)
            finish!()
            start!(column + newline)
        end
        if !newline
            current = isagent(row[column+1])
            if current != agent
                finish!()
                agent = current
                style = writing(agent)
            end
            write(output, glyph)
            offsets = last(block.offsets)
            for i in 1:size
                push!(offsets, column)
            end
            offsets[end] = column + length(glyph)
        end
        column += length(glyph)
    end
    finish!()
    block
end

# Rich output may hide Markdown delimiters. Associate its visible fragments
# with the original source rather than counting rail characters as text.
function formatted!(block, row, layout, source)
    block.rich = true
    appendreply!(block.lines, block.figures, layout, source)
    column = 0
    for line in block.lines
        offsets = Int[column]
        leading = true
        for (i, span) in enumerate(line)
            rail = i == 1 && span.content == "│ "
            for char in span.content
                leading &= rail || isspace(char)
                found = leading ? nothing : findnext(letter -> letter.char == char, row.chars, column+1)
                if !isnothing(found)
                    column = found - 1
                    isspace(char) || (offsets[end] = column)
                end
                for _ in 1:textwidth(char)
                    push!(offsets, column)
                end
                column += !isnothing(found)
                offsets[end] = column
            end
        end
        push!(block.offsets, offsets)
    end
    isempty(block.lines) ? literal!(block, row, layout.width) : block
end

function Typeset(row, layout)
    block = Typeset(row)
    source = isempty(row.chars) ? nothing : first(row.chars).source
    rich = !isnothing(source) && source.agent && iszero(row.depth) && layout.width > 2 &&
        (hasvisual(source.text) || occursin(r"\*|`|^\s*[#>]|\n\s*[-+]|\[.+\]\(|<https?://"im, source.text)) && spelling(row) == source.text
    rich ? formatted!(block, row, layout, source.text) : literal!(block, row, layout.width)
end

# A run of keystrokes at the tail of a long paragraph only rewraps its
# trailing visual lines. Include the previous line for a changing word break.
function reflow!(block, row, layout)
    column = row.changed
    line = length(block.lines)
    while line > 1 && first(block.offsets[line]) >= column
        line -= 1
    end
    line = max(1, line - 1)
    start = first(block.offsets[line])
    resize!(block.lines, line-1)
    resize!(block.offsets, line-1)
    block.revision = row.revision
    literal!(block, row, layout.width, start)
end

function Base.append!(paper::Paper, block::Typeset)
    offset = length(paper.lines)
    append!(paper.lines, block.lines)
    append!(paper.offsets, block.offsets)
    push!(paper.ranges, offset+1:length(paper.lines))
    for (range, figure) in block.figures
        push!(paper.figures, (range .+ offset) => figure)
    end
end

function output!(paper, model, id, layout)
    view = model.views[id]
    if !isempty(view.cards)
        appendtools!(paper, view[(:cards, :groups, :labels, :expanded)], layout.width, layout.activity.grouped)
    end
    decoration = get(model.display.sessions, id, nothing)
    if !isnothing(decoration)
        for figure in decoration.scene.inline
            start = length(paper.lines)
            append!(paper.lines, (Span[] for _ in 1:figure.rows))
            push!(paper.figures, (start+1:length(paper.lines)) => figure)
        end
    end
    isempty(view.streaming) || appendreply!(paper.lines, paper.figures, layout, view.streaming; live=true)
end

function typeset!(cache, model, page, width)
    paper = cache.paper
    if cache.version != page.version
        empty!(paper)
        layout = ReplyLayout(model.activity, Fix1(thumbnail!, model), width, Tachikoma.graphics_protocol())
        if !haskey(cache.blocks, first(page.rows))
            empty!(cache.blocks)
        end
        outputs = Dict{String,Symbol}()
        for slot in slots(model.views[model.selected])
            view = model.views[slot]
            if !isempty(view.pending) || !isempty(view.cards) || !isempty(view.streaming) || haskey(model.display.sessions, slot)
                outputs[string(something(view.run, slot))] = slot
            end
        end
        for row in page.rows
            block = get(cache.blocks, row, nothing)
            if !isnothing(block) && !block.rich && block.revision + 1 == row.revision
                reflow!(block, row, layout)
            elseif isnothing(block) || block.revision != row.revision
                block = cache.blocks[row] = Typeset(row, layout)
            end
            source = isempty(row.chars) ? nothing : first(row.chars).source
            turn = isempty(row.prompt) && !isnothing(source) && !source.agent ? source.turn : row.prompt
            if !isempty(paper.lines) && (isempty(row.chars) || !isagent(first(row.chars)))
                push!(paper.lines, Span[])
                push!(paper.offsets, Int[])
            end
            append!(paper, block)
            if haskey(outputs, turn)
                slot = pop!(outputs, turn)
                isempty(model.views[slot].pending) || push!(paper.running, first(last(paper.ranges)))
                output!(paper, model, slot, layout)
                append!(paper.offsets, (Int[] for _ in length(paper.offsets)+1:length(paper.lines)))
            end
        end
        for slot in values(outputs)
            output!(paper, model, slot, layout)
        end
        cache.version = page.version
    end
    paper
end
