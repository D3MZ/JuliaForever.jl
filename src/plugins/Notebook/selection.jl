mutable struct Writer
    const client::UUID
    const session::String
    const page::Page
    const undo::Vector{Inscription}
    const redo::Vector{Inscription}
    const pending::Vector{Inscription}
    const revisions::Dict{String,String}
    anchor::Letter
    caret::Letter
    revision::Int
    reveal::Bool
end

function Writer(client, session, entries, changes)
    page = mergepage!(Page(), entries, changes.edits)
    row = last(page.rows)
    tail = anchored(page, length(page.rows), length(row))
    Writer(client, string(session), page, Inscription[], Inscription[], Inscription[], Dict{String,String}(), tail, tail, changes.revision, true)
end

paragraph(writer) = writer.page.rows[writer.caret.row]
isselected(writer) = location(writer.anchor) != location(writer.caret)
selection(writer::Writer) = location(writer.anchor) <= location(writer.caret) ? (writer.anchor, writer.caret) : (writer.caret, writer.anchor)

function point!(writer, letter; extend=false)
    writer.caret = letter
    extend || (writer.anchor = letter)
    writer.reveal = true
    letter
end

function selectedletters(page, left, right)
    rows = page.rows
    Iterators.flatmap(left.row:right.row) do i
        row = rows[i]
        from = i == left.row ? left.column + 1 : 0
        to = i == right.row ? right.column : length(row)
        (row[column] for column in from:to)
    end
end
selectiontext(writer::Writer) = join(glyph(letter) for letter in selectedletters(writer.page, selection(writer)...))

function adjacent(writer, direction)
    row, column = location(writer.caret)
    rows = writer.page.rows
    if direction < 0 && iszero(column) && row > 1
        rows[row-1][length(rows[row-1])]
    elseif direction > 0 && column == length(rows[row]) && row < length(rows)
        rows[row+1][0]
    else
        chars = rows[row].chars
        next = clamp(column + direction, 0, length(chars))
        while 0 < next < length(chars) && !Base.Unicode.isgraphemebreak(chars[next].char, chars[next+1].char)
            next += direction
        end
        rows[row][next]
    end
end

isnewline(letter) = letter.char == '\n'
function linebounds(row, column)
    left = something(findprev(isnewline, row.chars, column), 0)
    right = something(findnext(isnewline, row.chars, column + 1), length(row) + 1) - 1
    left, right
end

function passage(row, column)
    before = findprev(isagent, row.chars, column)
    after = findnext(isagent, row.chars, column + 1)
    if !isnothing(before) || !isnothing(after)
        something(before, 0), something(after, length(row) + 1) - 1
    else
        blank(i) = 1 < i <= length(row) && isnewline(row[i-1]) && isnewline(row[i])
        left = something(findprev(blank, 1:length(row), column), 0)
        right = something(findnext(blank, 1:length(row), column + 2), length(row) + 2) - 2
        left, right
    end
end

struct Excerpt
    text::String
    stop::Letter
    source::Union{Nothing,NotebookEntry}
    citation::String
end

function excerpt(writer::Writer)
    row = paragraph(writer)
    if isselected(writer)
        Excerpt(selectiontext(writer), last(selection(writer)), nothing, "")
    else
        column = writer.caret.column
        left, right = passage(row, column)
        start, stop = linebounds(row, column)
        if column == stop && start < column && row[start+1].char == '@' && !isagent(row[start+1])
            left, right = start, stop
        elseif iszero(stop - start) && start > 0 && stop < length(row)
            left = right = column
        end
        text = spelling(row, left+1:right)
        origin = left > 0 && isagent(row[left]) ? row[left].source : right < length(row) ? row[right+1].source : nothing
        if !isnothing(origin) && origin.agent
            start, stop = first(linebounds(row, left)), last(linebounds(row, right))
            citation = strip(spelling(row, start+1:left) * spelling(row, right+1:stop))
            Excerpt(replace(strip(text), r"^<\s+" => ""), row[right], origin, citation)
        else
            Excerpt(text, row[right], nothing, "")
        end
    end
end

function prompt(excerpt::Excerpt, turns, page::Page)
    text = excerpt.text
    if isempty(excerpt.citation) || startswith(text, '@')
        text
    else
        source = Symbol(first(eachsplit(excerpt.source.turn, ':')))
        index = findfirst(==(source), collect(Symbol, turns))
        reference = if isnothing(index)
            ""
        else
            originals = (first(run).source for run in page.entries)
            join("> @$(messageid(index)): $(first(eachsplit(entry.text, '\n')))\n" for entry in originals if !entry.agent && entry.turn == string(source))
        end
        string(text, "\n\n", reference, "> ", excerpt.citation)
    end
end
