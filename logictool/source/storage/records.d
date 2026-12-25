module storage.records;
import memory;
import storage.format;
import block;
import json;

struct Change
{
    ulong number;
    Block block;
    bool deleted;
}
struct Summary
{
    string id, title, summary;
    string[] paths;
}
struct FileState
{
    string path, version_, receiptVersion;
    bool dirty, pending;
    ulong[] required, receipts;
    bool absent() const { return !version_.length || version_ == "deleted"; }
    bool refreshing() const { return required.length != 0; }
}
struct Location
{
    Segment* segment;
    ulong offset, summary;
    uint length;
    bool deleted;
    string id;
    Summary preview()
    {
        auto r = segment.reader(summary);
        Summary s;
        s.id = r.field(128);
        s.title = r.field(512);
        s.summary = r.field(240);
        s.paths = r.strings(256);
        return s;
    }
    Block read()
    {
        auto r = segment.reader(offset);
        if (length > segment.end-offset) corrupt();
        r.data = r.data[0 .. offset+length];
        Block b;
        b.id = r.field(128);
        b.feature = r.field(256);
        b.title = r.field(512);
        b.description = r.field(16384);
        b.keywords = r.strings(64,128);
        b.scripts = r.strings(256);
        if (r.pos != r.data.length)
        {
            b.memories = alloc!LogicMemory(r.count(maxMemories));
            foreach (ref entry; b.memories)
                entry = LogicMemory(r.field(maxMemoryKey),r.field(maxMemoryDescription));
        }
        r.finish();
        return b;
    }
}
Location location(Reader r)
{
    Location loc;
    loc.segment = r.segment;
    loc.deleted = r.count(1) != 0;
    if (!loc.deleted)
    {
        loc.offset = r.integer();
        loc.length = r.count(2*MiB);
        loc.summary = r.integer();
        loc.id = r.field(128);
    }
    return loc;
}
Location record(ref Index db, ulong number)
{
    foreach_reverse (i; 0 .. db.segments.length)
    {
        Reader r;
        if (db.numberRow(number,i,r)) return location(r);
    }
    corrupt();
}
ulong[] readIds(ref Reader r)
{
    uint n = r.count();
    if (n > (r.data.length-r.pos)/8) corrupt();
    auto ids = alloc!ulong(n);
    foreach (ref id; ids) id = r.integer();
    return ids;
}
FileState fileState(ref Index db, string path)
{
    FileState state;
    state.path = path;
    foreach_reverse (ref s; db.segments)
    {
        Reader r;
        if (!s.table(Table.files).lookup(path,r)) continue;
        state.version_ = r.field(128);
        state.dirty = r.count(1) != 0;
        state.pending = r.count(1) != 0;
        state.receiptVersion = r.field(128);
        state.required = r.readIds();
        state.receipts = r.readIds();
        break;
    }
    return state;
}
struct Builder
{
    ulong start;
    Buffer data;
    size_t offset() { return start+data.length; }
    void begin(ulong at)
    {
        start = at;
        foreach (i; 0 .. Table.count) data.integer(0,8);
    }
    void directory(Table kind, ulong[] rows)
    {
        data.patch(kind*8,offset,8);
        data.integer(rows.length);
        foreach (pos; rows) data.integer(pos,8);
    }
    void blocks(Change[] changes)
    {
        sort!((a,b) => a.number < b.number)(changes);
        auto numbers = alloc!ulong(changes.length);
        Vec!(Change*) names;
        auto locations = alloc!Location(changes.length);
        foreach (i, ref c; changes)
        {
            if (c.deleted) continue;
            names.add(&c);
            auto loc = &locations[i];
            loc.offset = offset;
            auto b = c.block;
            data.field(b.id); data.field(b.feature); data.field(b.title); data.field(b.description);
            data.strings(b.keywords);
            data.strings(b.scripts);
            if (b.memories.length)
            {
                data.integer(b.memories.length);
                foreach (ref entry; b.memories)
                {
                    data.field(entry.key);
                    data.field(entry.description);
                }
            }
            loc.length = cast(uint)(offset-loc.offset);
            loc.summary = offset;
            data.field(b.id); data.field(b.title);
            data.field(b.description[0 .. boundary(b.description,240)]);
            data.strings(b.scripts);
        }
        foreach (i, ref c; changes)
        {
            numbers[i] = offset;
            data.integer(c.number,8);
            data.integer(c.deleted);
            if (c.deleted) continue;
            auto loc = &locations[i];
            data.integer(loc.offset,8);
            data.integer(loc.length);
            data.integer(loc.summary,8);
            data.field(c.block.id);
        }
        directory(Table.numbers,numbers);
        sort!((a,b) => before(a.block.id,b.block.id))(names.items);
        auto entries = alloc!ulong(names.length);
        foreach (i,c; names.items)
        {
            entries[i] = offset;
            data.field(c.block.id);
            data.integer(c.number,8);
        }
        directory(Table.names,entries);
    }
    void files(FileState[] states)
    {
        sort!((a,b) => before(a.path,b.path))(states);
        auto rows = alloc!ulong(states.length);
        foreach (i,ref state; states)
        {
            rows[i] = offset;
            data.field(state.path);
            data.field(state.version_);
            data.integer(state.dirty);
            data.integer(state.pending);
            data.field(state.receiptVersion);
            foreach (ids; [state.required,state.receipts])
            {
                data.integer(ids.length);
                foreach (id; ids) data.integer(id,8);
            }
        }
        directory(Table.files,rows);
    }
}
