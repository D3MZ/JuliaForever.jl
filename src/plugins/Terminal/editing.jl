commanding(model) = length(model.input.lines) > 1 || !isempty(first(model.input.lines))
editkey!(model, key::Symbol) = editkey!(model, KeyEvent(key))

function insertdraft!(model::Terminal, draft)
    clean = replace(draft, "\r\n" => "\n", '\r' => '\n', '\t' => "    ")
    text = filter(c -> isvalid(c) && (!iscntrl(c) || c == '\n'), clean)
    author = writer(model)
    linestart = iszero(author.caret.column) || isnewline(author.caret)
    if commanding(model) || linestart && startswith(text, '/') && !occursin('\n', text) && !isselected(author)
        for c in text
            handle_key!(model.input, c == '\n' ? KeyEvent(:enter) : KeyEvent(:char, c))
        end
    else
        replace!(writer(model), text)
    end
end

function insertdictation!(author::Writer, text)
    row, column = paragraph(author), author.caret.column
    before = column > 0 && !isspace(row[column].char) ? " " : ""
    after = column < length(row) && !isspace(row[column+1].char) ? " " : ""
    replace!(author, before * text * after)
end

function clearpassage!(author)
    row = paragraph(author)
    left, right = passage(row, author.caret.column)
    if isempty(row.prompt) && all(i -> isnothing(row[i].source), left+1:right)
        point!(author, row[left])
        point!(author, row[right]; extend=true)
        replace!(author, "")
    end
end

function vertical(model, direction)
    author = writer(model)
    paper = model.transcript.paper
    row = author.caret.row
    if model.transcript.version == author.page.version
        line, x = coordinate(paper, author.caret)
        range = paper.ranges[row]
        adjacent = clamp(row+direction, eachindex(paper.ranges))
        next = if line+direction in range
            line+direction
        elseif direction < 0
            first(range) == 1 ? 1 : last(paper.ranges[adjacent])
        else
            last(range) == length(paper.lines) ? last(range) : first(paper.ranges[adjacent])
        end
        address(paper, author.page, next, x)
    else
        rows = author.page.rows
        target = rows[clamp(row+direction, eachindex(rows))]
        target[min(author.caret.column, length(target))]
    end
end

function editkey!(model, event::KeyEvent)
    author, key = writer(model), event.key
    if commanding(model)
        handle_key!(model.input, event)
    elseif key === :char
        insertdraft!(model, string(event.char))
    elseif key === :enter
        replace!(author, "\n")
    elseif key in (:backspace, :delete)
        isselected(author) || point!(author, adjacent(author, key === :backspace ? -1 : 1); extend=true)
        replace!(author, "")
    elseif key in (:left, :right, :shift_left, :shift_right)
        point!(author, adjacent(author, key in (:left, :shift_left) ? -1 : 1); extend=key in (:shift_left, :shift_right))
    elseif key in (:up, :down, :shift_up, :shift_down)
        point!(author, vertical(model, key in (:up, :shift_up) ? -1 : 1); extend=key in (:shift_up, :shift_down))
    elseif key in (:home, :end_key, :shift_home, :shift_end_key)
        row = paragraph(author)
        start, stop = linebounds(row, author.caret.column)
        point!(author, row[key in (:home, :shift_home) ? start : stop]; extend=key in (:shift_home, :shift_end_key))
    end
    model
end

wordchar(letter::Letter) = wordchar(letter.char)
wordchar(char) = isletter(char) || isnumeric(char) || char == '_'
function wordboundary(line, col, direction)
    inbounds(column) = direction == -1 ? column > 0 : column < length(line)
    nextchar(column) = line[column + (direction == 1)]
    while inbounds(col) && !wordchar(nextchar(col))
        col += direction
    end
    while inbounds(col) && wordchar(nextchar(col))
        col += direction
    end
    col
end

function spanedit!(model, direction, erase, line=false)
    if commanding(model)
        input = model.input
        chars = input.lines[input.cursor_row]
        column = input.cursor_col
        to = line ? (direction < 0 ? 0 : length(chars)) : wordboundary(chars, column, direction)
        left, right = minmax(column, to)
        erase && deleteat!(chars, left+1:right)
        input.cursor_col = erase ? left : to
    else
        author = writer(model)
        row = paragraph(author)
        column = author.caret.column
        bounds = linebounds(row, column)
        to = line ? bounds[direction < 0 ? 1 : 2] : wordboundary(row.chars, column, direction)
        point!(author, row[to]; extend=erase)
        erase && replace!(author, "")
    end
    model
end

act!(model, ::Val{:word_left}, event) = spanedit!(model, -1, false)
act!(model, ::Val{:word_right}, event) = spanedit!(model, 1, false)
act!(model, ::Val{:delete_word_left}, event) = spanedit!(model, -1, true)
act!(model, ::Val{:delete_word_right}, event) = spanedit!(model, 1, true)
act!(model, ::Val{:delete_to_start}, event) = spanedit!(model, -1, true, true)
act!(model, ::Val{:delete_to_end}, event) = spanedit!(model, 1, true, true)
act!(model, ::Val{:undo}, event) = invert!(writer(model), writer(model).undo, writer(model).redo)
act!(model, ::Val{:redo}, event) = invert!(writer(model), writer(model).redo, writer(model).undo)
