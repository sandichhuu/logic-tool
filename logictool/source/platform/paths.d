module platform.paths;
import memory;

struct Output
{
    uint code;
    string data, diagnostic;
}

string slashes(string path)
{
    foreach (c; path) if (c == '\\')
    {
        auto s = alloc!char(path.length);
        foreach (i, b; path) s[i] = b == '\\' ? '/' : b;
        return cast(string)s;
    }
    return path;
}

string parentPath(string path)
{
    size_t i = path.length;
    while (i && path[i-1] != '/') i--;
    if (!i) return null;
    version (Windows)
    {
        if (i == 3 && path[1] == ':') return i == path.length ? null : path[0 .. i];
        if (starts(path, "//"))
        {
            size_t separators;
            foreach (c; path[2 .. i]) if (c == '/') separators++;
            if (separators < 2) return null;
        }
    }
    if (i == 1) return path.length == 1 ? null : "/";
    return path[0 .. i-1];
}
