module block;
import json;
import memory;
import platform.os;

struct Block
{
    string id, feature, title, description;
    string[] keywords, scripts;
    void emit(ref Buffer b)
    {
        b.add("{\"id\":"); b.quoted(id);
        b.add(",\"feature\":"); b.quoted(feature);
        b.add(",\"title\":"); b.quoted(title);
        b.add(",\"description\":"); b.quoted(description);
        b.add(",\"keywords\":"); b.array(keywords);
        b.add(",\"scripts\":"); b.array(scripts);
        b.put('}');
    }
    bool same(ref Block other)
    {
        if (id != other.id || feature != other.feature || title != other.title ||
            description != other.description || keywords.length != other.keywords.length ||
            scripts.length != other.scripts.length) return false;
        foreach (i, s; keywords) if (s != other.keywords[i]) return false;
        foreach (i, s; scripts) if (s != other.scripts[i]) return false;
        return true;
    }
}
string checkId(string id)
{
    if (!id.length || id.length > 128) invalidInput("Invalid ID length.");
    foreach (i, c; id)
        if (!(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || i && (c == '-' || c == '_' || c == '.')))
            invalidInput("Invalid block ID.");
    return id;
}
private bool directoryName(string name, string lower)
{
    if (name.length != lower.length) return false;
    foreach (i,c; name)
    {
        if ((c >= 'A' && c <= 'Z' ? c+32 : c) != lower[i]) return false;
    }
    return true;
}
bool excluded(string path)
{
    size_t start;
    foreach (i,c; path)
        if (c == '/')
        {
            auto name = path[start .. i];
            if (directoryName(name,".git") || directoryName(name,".logictool") || directoryName(name,".dub") ||
                (!start && (directoryName(name,"temp") || directoryName(name,"dist")))) return true;
            start = i+1;
        }
    return false;
}
string normalize(string input)
{
    auto path = slashes(input);
    if (!path.length || path.length > 4096 || excluded(path)) invalidInput("Invalid script path.");
    size_t start;
    foreach (i; 0 .. path.length+1)
    {
        if (i < path.length && (path[i] == ':' || path[i] == '*' || path[i] == '?'))
            invalidInput("Drive, stream and wildcard paths are not allowed.");
        if (i < path.length && path[i] != '/') continue;
        auto name = path[start .. i];
        if (!name.length || name[$-1] == '.' || name[$-1] == ' ') invalidInput("Invalid path segment.");
        start = i+1;
    }
    return path;
}
string canonicalFile(string path)
{
    auto mark = used;
    size_t start;
    Buffer found;
    foreach (i; 0 .. path.length+1)
    {
        if (i < path.length && path[i] != '/') continue;
        string name;
        uint flags = namedAttributes(local(path[0 .. i]),name);
        if (flags == uint.max || (flags & 1024) || ((flags & 16) != 0) != (i < path.length))
        {
            used = mark;
            return null;
        }
        if (found.length || name != path[start .. i])
        {
            if (!found.length) found.add(path[0 .. start]);
            found.add(name);
            if (i < path.length) found.put('/');
        }
        start = i+1;
    }
    if (found.length) return found.str;
    used = mark;
    return path;
}
bool regular(string path)
{
    auto mark = used;
    scope(exit) used = mark;
    return path == canonicalFile(path);
}
string[] list(Value* row, bool scripts, bool preserveDuplicates = false)
{
    auto v = row.require(scripts ? "scripts" : "keywords", '[');
    if (scripts ? !v.count || v.count > 256 : v.count > 64) invalidInput("Invalid array size.");
    Map!bool seen;
    Vec!string result;
    for (auto p = v.child; p; p = p.next)
    {
        if (p.kind != '"' || !p.value.length || p.value.length > (scripts ? 4096 : 128))
            invalidInput("Invalid script or keyword.");
        auto s = scripts ? normalize(p.value) : p.value;
        if (preserveDuplicates) result.add(s);
        else if (!seen.get(s)) { seen.entry(s) = true; result.add(s); }
    }
    return result.items;
}
Block parseBlock(Value* row, bool preserveKeywords = false)
{
    if (row.raw.length > 256*1024) invalidInput("Block exceeds 256 KiB.");
    row.fields("id", "feature", "title", "description", "keywords", "scripts");
    return Block(checkId(row.text("id",128)), row.text("feature",256), row.text("title",512),
                 row.text("description",16384), list(row,false,preserveKeywords), list(row,true));
}
