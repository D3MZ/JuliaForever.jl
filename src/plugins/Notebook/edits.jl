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

function Base.replace!(writer::Writer, text)
    left, right = selection(writer)
    if !isempty(text) || isselected(writer)
        turn = writer.page.rows[left.row].prompt
        erase = [letter.id for letter in selectedletters(writer.page, left, right)]
        after = anchored(writer.page, location(left)...)
        edit = inscription(writer, after.id, erase, text)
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
        erase = ["$(prior.id):$(i-1)" for i in 1:length(prior.text)]
        if !isnothing(prior.restore)
            append!(erase, (letter.id for letter in page.removed[prior.restore]))
        end
        restore = isempty(prior.erase) ? nothing : prior.id
        edit = inscription(writer, prior.after, erase, "", restore)
        apply!(page, edit)
        layout!(page)
        point!(writer, isnothing(restore) ? page.letters[prior.after] : last(page.removed[restore]))
        push!(writer.pending, edit)
        push!(to, edit)
        revise!(writer, paragraph(writer).prompt)
    end
    writer
end

function stage!(writer, stop)
    row = writer.page.rows[stop.row]
    left = stop.column
    erase = left < length(row) && isnewline(row[left+1]) ? [row[left+1].id] : String[]
    after = anchored(writer.page, location(stop)...)
    edit = inscription(writer, after.id, erase, string(PARAGRAPH))
    anchor = record!(writer.page, edit, after, stop)
    push!(writer.pending, edit)
    point!(writer, anchor)
    anchor.id
end
