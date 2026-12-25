module index.postings;
import memory;
import index.tokenize;
import storage.format;
import storage.records;

struct Posting
{
    ulong id;
    ubyte mask;
}
struct List
{
    Segment* segment;
    ulong start;
    uint count;
    bool weighted;
    size_t stride() { return weighted ? 9 : 8; }
    ulong id(size_t index)
    {
        if (index >= count) corrupt();
        return segment.value(start+index*stride);
    }
    uint weight(size_t index)
    {
        if (!weighted) return 0;
        auto mask = segment.value(start+index*9+8,1);
        return mask&1 ? 10 : mask&2 ? 8 : mask&4 ? 6 : mask&8 ? 4 : 1;
    }
    size_t advance(size_t at, ulong target)
    {
        if (at >= count || id(at) >= target) return at;
        at++;
        if (at >= count || id(at) >= target) return at;
        size_t hi = count;
        while (at < hi)
        {
            auto mid = (at+hi)/2;
            if (id(mid) < target) at = mid+1;
            else hi = mid;
        }
        return at;
    }
}
List lookup(ref Segment segment, Table kind, string key)
{
    Reader r;
    if (!segment.table(kind).lookup(key,r)) return List.init;
    uint n = r.count();
    List list = List(&segment,r.integer(),n,kind == Table.terms);
    if (list.start < segment.start || list.start > segment.end || n > (segment.end-list.start)/list.stride) corrupt();
    return list;
}
ulong[] owners(ref Index db, string path)
{
    Vec!ulong ids;
    foreach (i,ref segment; db.segments)
    {
        auto list = segment.lookup(Table.paths,path);
        foreach (k; 0 .. list.count)
        {
            auto id = list.id(k);
            if (db.latest(id,i)) ids.add(id);
        }
    }
    return ids.items;
}
string[] related(ref Index db, string path)
{
    auto ids = db.owners(path);
    auto result = alloc!string(ids.length);
    foreach (i,id; ids) result[i] = db.record(id).id;
    sort!before(result);
    return result;
}
alias Dictionary = Map!(Vec!Posting);
void store(ref Builder writer, Table kind, ref Dictionary dict)
{
    Vec!string keys;
    foreach (ref e; dict.slots) if (e.key.length) keys.add(e.key);
    sort!before(keys.items);
    auto rows = alloc!ulong(keys.length);
    foreach (i,key; keys.items)
    {
        auto list = dict.get(key).items;
        rows[i] = writer.offset;
        writer.data.field(key);
        writer.data.integer(list.length);
        writer.data.integer(writer.offset+8,8);
        foreach (ref p; list)
        {
            writer.data.integer(p.id,8);
            if (kind == Table.terms) writer.data.put(cast(char)p.mask);
        }
    }
    writer.directory(kind,rows);
}
private struct TermCollector
{
    Dictionary terms;
    ulong id;
    void add(string key, ubyte mask)
    {
        auto list = &terms.entry(key);
        if (list.length && list.data[list.length-1].id == id)
            list.data[list.length-1].mask |= mask;
        else list.add(Posting(id,mask));
    }
}

struct RunBudget
{
    enum maxWords = 128*1024;
    enum maxRecords = 10000;
    TokenCount tokens;
    size_t bytes, records;
    void include(ref Change change)
    {
        records++;
        if (change.deleted) return;
        auto b = &change.block;
        termsOf(*b,tokens);
        tokens.words += b.scripts.length+1;
        bytes += b.id.length + b.title.length + b.description.length + b.feature.length;
        foreach (word; b.keywords) bytes += word.length;
        foreach (path; b.scripts) bytes += path.length;
        foreach (ref entry; b.memories) bytes += entry.key.length + entry.description.length + 8;
    }
    bool full() const
    {
        return tokens.words >= maxWords || bytes >= 4*MiB || records >= maxRecords;
    }
}

void postings(ref Builder writer, Change[] changes)
{
    TermCollector collector;
    Dictionary features, paths;
    foreach (ref c; changes)
    {
        if (c.deleted) continue;
        collector.id = c.number;
        termsOf(c.block,collector);
        features.entry(c.block.feature).add(Posting(c.number));
        foreach (path; c.block.scripts) paths.entry(path).add(Posting(c.number));
    }
    writer.store(Table.terms,collector.terms);
    writer.store(Table.features,features);
    writer.store(Table.paths,paths);
}
