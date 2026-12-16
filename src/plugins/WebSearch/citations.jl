function citedtext(parts)
    text = join(get(part, :text, get(part, :refusal, "")) for part in parts)
    sources = (item for part in parts for key in (:annotations, :citations) for item in asitems(get(part, key, ()))
        if item.type in ("url_citation", "web_search_result_location") && !get(item, :uncited, false))
    cite(text, sources)
end

function cite(text, sources)
    links = unique!(source -> source.url, [source for source in sources if !occursin(source.url, text)])
    isempty(links) ? text : string(text, "\n\n", join(sourcelink.(links), " · "))
end

function sourcelink(source)
    title = replace(sanitize(something(get(source, :title, nothing), source.url)), r"[\[\]\r\n]" => " ")
    url = replace(source.url, '(' => "%28", ')' => "%29", ' ' => "%20")
    "[$title]($url)"
end
