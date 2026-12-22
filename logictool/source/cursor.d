module cursor;
import memory;
import cli;
import json;
import storage.format;

struct Key
{
    string name;
    uint rank;
}
bool better(Key a, Key b)
{
    return a.rank == b.rank ? before(a.name,b.name) : a.rank > b.rank;
}
struct Page
{
    string prefix;
    Key after;
    void begin(ref Request r, ulong revision, string normalized = null)
    {
        Buffer b;
        b.put(1); b.field(r.method); b.integer(revision,8);
        b.field(normalized); b.field(r.path); b.field(r.feature);
        b.integer(r.limit); b.put(cast(char)r.full);
        prefix = b.str;
        auto token = r.cursor;
        if (!token.length) return;
        if (token.length % 2 || token.length < 26) invalidInput("Malformed cursor.");
        auto decoded = alloc!char(token.length/2);
        foreach (i, ref c; decoded) c = cast(char)(nibble(token[2*i])*16+nibble(token[2*i+1]));
        auto data = cast(string)decoded;
        if (data[0] != 1 || crc32(data[0 .. $-4]) != load(data,data.length-4,4))
            invalidInput("Malformed cursor.");
        if (!starts(data,prefix)) fail("STALE_CURSOR","Revision or query changed.");
        if (data.length <= prefix.length+8) invalidInput("Missing cursor key.");
        after.rank = cast(uint)load(data,prefix.length,4);
        after.name = data[prefix.length+4 .. $-4];
        if (!validUtf8(after.name) || after.name.length > 4096) invalidInput("Invalid cursor key.");
    }
    void finish(ref Buffer result, bool more, Key last)
    {
        result.add(",\"nextCursor\":");
        if (more)
        {
            Buffer b;
            b.add(prefix);
            b.integer(last.rank);
            b.add(last.name);
            b.integer(crc32(b.str));
            result.quoted(hex(b.str));
        }
        else result.add("null");
    }
}
