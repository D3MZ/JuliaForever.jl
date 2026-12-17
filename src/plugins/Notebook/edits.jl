function inscription(writer, after, erase, text, restore=nothing)
    Inscription(uuid4(), after, erase, text, "", writer.page.clock + 1, writer.client, false, restore)
end

function revise!(writer::Writer, turn)
    if !isempty(turn)
        row = writer.page.origins[turn]
        left, right = passage(row, length(row))
        writer.revisions[turn] = replace(strip(spelling(row, left+1:right)), r"^<\s+" => "")
    end
end

function ismine(writer, letter)
    writer.page.insertions[letter.address.run].client == writer.client
end

function clearpassage!(author)
    row = paragraph(author)
    left, right = passage(row, author.caret.column)
    if isempty(row.prompt) && all(i -> ismine(author, row[i]), left+1:right)
        point!(author, row[left])
        point!(author, row[right]; extend=true)
        replace!(author, "")
    end
end

function Base.replace!(writer::Writer, text)
    left, right = selection(writer)
    if !isempty(text) || isselected(writer)
        turn = writer.page.rows[left.row].prompt
        erase = [string(letter.address) for letter in selectedletters(writer.page, left, right)]
        after = anchored(writer.page, location(left)...)
        edit = inscription(writer, string(after.address), erase, text)
        point!(writer, record!(writer.page, edit, after, right))
        push!(writer.pending, edit)
        empty!(writer.redo)
        push!(writer.undo, edit)
        revise!(writer, turn)
    end
    writer
end

# Retract only this author's operations. Another author's concurrent deletion
# retains its own tombstone even when the original deletion is undone.
function invert!(writer, from, to)
    if !isempty(from)
        prior = pop!(from)
        page = writer.page
        erase = isempty(prior.text) ? String[] : [string(prior.id)]
        isnothing(prior.restore) || append!(erase, page.insertions[string(prior.restore)].erase)
        restore = isempty(prior.erase) ? nothing : prior.id
        edit = inscription(writer, prior.after, erase, "", restore)
        apply!(page, edit)
        layout!(page)
        caret = isnothing(restore) ? page[prior.after] : last(targets(page, last(prior.erase)))
        point!(writer, visible(page, caret))
        push!(writer.pending, edit)
        push!(to, edit)
        revise!(writer, paragraph(writer).prompt)
    end
    writer
end

function stage!(writer, stop)
    row = writer.page.rows[stop.row]
    left = stop.column
    erase = left < length(row) && isnewline(row[left+1]) ? [string(row[left+1].address)] : String[]
    after = anchored(writer.page, location(stop)...)
    edit = inscription(writer, string(after.address), erase, string(PARAGRAPH))
    anchor = record!(writer.page, edit, after, stop)
    push!(writer.pending, edit)
    point!(writer, anchor)
    string(anchor.address)
end
