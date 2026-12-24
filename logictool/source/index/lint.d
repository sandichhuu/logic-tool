module index.lint;
import block;
import json;
import memory;
import index.tokenize;

private string normalized(string text)
{
    auto bytes = alloc!char(text.length);
    size_t count;
    bool separator;
    foreach (c; text)
    {
        if (!tokenByte(c))
        {
            separator = count != 0;
            continue;
        }
        if (separator) bytes[count++] = ' ';
        separator = false;
        bytes[count++] = cast(char)(c >= 'A' && c <= 'Z' ? c+32 : c);
    }
    return cast(string)bytes[0 .. count];
}

private string[] shortDescriptionWords(string text)
{
    if (!text.length || text.length > 512) return null;
    Vec!string words;
    size_t start;
    foreach (i; 0 .. text.length+1)
    {
        if (i != text.length && text[i] != ' ') continue;
        words.add(text[start .. i]);
        start = i+1;
    }
    return words.length >= 6 ? words.items : null;
}

private bool oneWordApart(string[] a, string[] b)
{
    if (a.length > b.length) swap(a,b);
    if (b.length > a.length+1) return false;
    size_t first;
    while (first < a.length && a[first] == b[first]) first++;
    if (first == a.length) return a.length != b.length;
    size_t start = first + (a.length == b.length ? 1 : 0);
    foreach (i, word; a[start .. $])
        if (word != b[first+1+i]) return false;
    return true;
}

void lint(Block[] blocks, ref Buffer result)
{
    Map!string descriptions;
    auto nearCandidates = alloc!(string[])(blocks.length);
    bool hasWarnings;
    result.add("{\"checked\":"); result.num(blocks.length);
    result.add(",\"warnings\":[");
    void warn(string code, string id, string field = null, string value = null)
    {
        if (hasWarnings) result.put(',');
        hasWarnings = true;
        result.add("{\"code\":"); result.quoted(code);
        result.add(",\"id\":"); result.quoted(id);
        if (field.length)
        {
            result.put(','); result.quoted(field);
            result.put(':'); result.quoted(value);
        }
        result.put('}');
    }
    foreach (index,ref b; blocks)
    {
        Map!bool keywords;
        foreach (keyword; b.keywords)
        {
            auto key = normalized(keyword);
            if (!key.length) key = keyword;
            if (auto reported = keywords.get(key))
            {
                if (!*reported) warn("duplicate_keyword",b.id,"keyword",keyword);
                *reported = true;
            }
            else keywords.entry(key);
        }
        auto title = normalized(b.title);
        auto description = normalized(b.description);
        if (title.length && starts(description,title) &&
            (description.length == title.length || description[title.length] == ' '))
            warn("repeated_title",b.id);
        if (!description.length) continue;
        if (auto first = descriptions.get(description))
        {
            warn("duplicate_description",b.id,"otherId",*first);
            continue;
        }
        descriptions.entry(description) = b.id;
        auto words = nearCandidates[index] = shortDescriptionWords(description);
        if (!words.length) continue;
        foreach (i, previous; nearCandidates[0 .. index])
        {
            if (!previous.length || blocks[i].feature != b.feature || !oneWordApart(words,previous)) continue;
            warn("similar_description",b.id,"otherId",blocks[i].id);
            break;
        }
    }
    result.add("]}");
}
