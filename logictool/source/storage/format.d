module storage.format;
import memory;
import platform.os;
import json;

enum pageSize = 4096;
enum headerSize = 8192;
enum magic = "LTOOL001";
enum formatVersion = 1;
enum Table : uint { numbers, names, terms, features, paths, files, count }

private uint[256] crcTable()
{
    uint[256] result;
    foreach (uint i; 0 .. 256)
    {
        uint n = i;
        foreach (k; 0 .. 8) n = (n >> 1) ^ ((n & 1) ? 0xedb88320 : 0);
        result[i] = n;
    }
    return result;
}
immutable checksums = crcTable();
uint crc32(string data, uint prior = 0)
{
    uint crc = ~prior;
    foreach (c; data) crc = checksums[(crc ^ c) & 255] ^ (crc >> 8);
    return ~crc;
}
uint slotChecksum(string slot)
{
    return crc32(slot[16 .. $],crc32("\0\0\0\0",crc32(slot[0 .. 12])));
}
ulong load(string data, size_t offset, uint width = 8)
{
    if (offset > data.length || width > data.length-offset) corrupt();
    ulong n;
    foreach (i; 0 .. width) n |= cast(ulong)data[offset+i] << (8*i);
    return n;
}

struct Reader
{
    string data;
    size_t pos;
    Segment* segment;
    string take(size_t n)
    {
        if (pos > data.length || n > data.length-pos) corrupt();
        if (segment) segment.check(pos,n);
        auto start = pos;
        pos += n;
        return data[start .. pos];
    }
    ulong integer(uint width = 8) { return load(take(width),0,width); }
    uint count(uint limit = uint.max)
    {
        uint n = cast(uint)integer(4);
        if (n > limit) corrupt();
        return n;
    }
    string field(uint limit = 4096)
    {
        auto s = take(count(limit));
        if (!validUtf8(s)) corrupt();
        return s;
    }
    string[] strings(uint limit, uint size = 4096)
    {
        uint n = count(limit);
        if (n > (data.length-pos)/4) corrupt();
        auto list = alloc!string(n);
        foreach (ref s; list) s = field(size);
        return list;
    }
    void finish() { if (data.length != pos) corrupt(); }
}

struct Segment
{
    ulong start, length;
    uint level;
    string data;
    ubyte[] checked;
    bool rangesKnown;
    ulong low, high;
    string firstName, lastName;
    bool containsNumber(ulong id)
    {
        if (!rangesKnown)
        {
            auto rows = table(Table.numbers);
            if (rows.length)
            {
                low = rows.row(0).integer();
                high = rows.row(rows.length-1).integer();
                if (!low || high < low) corrupt();
            }
            rangesKnown = true;
        }
        return id >= low && id <= high;
    }
    bool findName(string id, out Reader r)
    {
        auto names = table(Table.names);
        if (!names.length) return false;
        if (!firstName.length)
        {
            firstName = names.row(0).field(128);
            lastName = names.row(names.length-1).field(128);
        }
        return !before(id,firstName) && !before(lastName,id) && names.lookup(id,r);
    }
    size_t end() { return start+length; }
    void check(size_t pos, size_t n)
    {
        if (pos < start || pos > end || n > end-pos) corrupt();
        if (!n) return;
        foreach (page; (pos-start)/pageSize .. (pos-start+n-1)/pageSize+1)
        {
            if (checked[page]) continue;
            size_t offset = start + page*pageSize;
            size_t stop = offset+pageSize > end ? end : offset+pageSize;
            if (crc32(data[offset .. stop]) != load(data,end+4*page,4)) corrupt();
            checked[page] = 1;
        }
    }
    Reader reader(size_t offset)
    {
        check(offset,0);
        return Reader(data[0 .. end],offset,&this);
    }
    ulong value(size_t offset, uint width = 8)
    {
        check(offset,width);
        return load(data,offset,width);
    }
    Directory table(Table kind)
    {
        auto offset = value(start + 8*kind);
        uint n = cast(uint)value(offset,4);
        if (n > (end-offset-4)/8) corrupt();
        return Directory(&this,offset+4,n);
    }
}
struct Directory
{
    Segment* segment;
    size_t offset, length;
    Reader row(size_t i)
    {
        if (i >= length) corrupt();
        return segment.reader(segment.value(offset+8*i));
    }
    size_t lower(K)(K key)
    {
        size_t lo, hi = length;
        while (lo < hi)
        {
            auto mid = (lo+hi)/2;
            auto r = row(mid);
            static if (is(K == string)) bool less = compare(r.field(16384),key) < 0;
            else bool less = r.integer() < key;
            if (less) lo = mid+1;
            else hi = mid;
        }
        return lo;
    }
    bool lookup(string key, out Reader r)
    {
        auto i = lower(key);
        if (i == length) return false;
        r = row(i);
        return r.field(16384) == key;
    }
}

struct Index
{
    Handle file;
    string data;
    ulong generation, revision, size, nextId = 1, count;
    uint slot;
    bool ready;
    string head;
    Segment[] segments;
    string state() { return !revision ? "missing" : ready ? "ready" : "partial"; }

    bool numberRow(ulong id, size_t i, out Reader row)
    {
        auto segment = &segments[i];
        if (!segment.containsNumber(id)) return false;
        auto t = segment.table(Table.numbers);
        auto k = segment.high-segment.low == t.length-1 ? id-segment.low : t.lower(id);
        if (k >= t.length) return false;
        row = t.row(k);
        return row.integer() == id;
    }
    bool latest(ulong id, size_t i)
    {
        Reader row;
        foreach_reverse (j; i+1 .. segments.length)
            if (segments[j].containsNumber(id) && numberRow(id,j,row)) return false;
        return true;
    }
    ulong resolve(string id)
    {
        foreach_reverse (i; 0 .. segments.length)
        {
            Reader r;
            if (segments[i].findName(id,r))
            {
                ulong n = r.integer();
                return latest(n,i) ? n : 0;
            }
        }
        return 0;
    }
    bool selectSlot(uint i)
    {
        auto bytes = data[pageSize*i .. pageSize*(i+1)];
        if (bytes[0 .. 8] != magic || slotChecksum(bytes) != load(bytes,12,4)) return false;
        auto gen = load(bytes,16);
        if (gen <= generation) return false;
        auto total = load(bytes,32), offset = load(bytes,40), len = load(bytes,48);
        if (total > data.length || offset < headerSize || offset > total || total-offset != len ||
            crc32(data[offset .. total]) != load(bytes,56,4)) return false;
        generation = gen;
        revision = load(bytes,24);
        size = total;
        slot = i;
        return true;
    }
    void parse()
    {
        data = mapFile(file);
        if (data.length < headerSize) corrupt();
        selectSlot(0);
        selectSlot(1);
        if (!generation || !revision) corrupt();
        if (load(data,slot*pageSize+8,4) != formatVersion)
            fail("UNSUPPORTED_FORMAT","Unsupported index format.");
        Reader r = Reader(data[0 .. size],load(data,slot*pageSize+40));
        ready = r.count(1) != 0;
        nextId = r.integer();
        count = r.integer();
        if (!nextId || count >= nextId) corrupt();
        head = r.field(128);
        auto n = r.count(1000000);
        if (n > (size-r.pos)/20) corrupt();
        segments = alloc!Segment(n);
        size_t minimum = headerSize;
        foreach (ref s; segments)
        {
            s.start = r.integer();
            s.length = r.integer();
            s.level = r.count(64);
            if (s.start < minimum || s.start > size || s.length < 8*Table.count ||
                s.length > size-s.start) corrupt();
            auto pages = (s.length+pageSize-1)/pageSize;
            minimum = s.end + 4*pages;
            if (minimum > load(data,slot*pageSize+40)) corrupt();
            s.data = r.data;
            s.checked = alloc!ubyte(pages);
        }
        r.finish();
    }
}
string indexPath() { return local(".logictool/index.bin"); }
Index openIndex(bool writer)
{
    Index db;
    auto attr = attributes(local(".logictool"));
    if (attr != uint.max && (attr & 0x410) != 16) fail("IO_ERROR","Unsafe index directory.");
    db.file = openFile(indexPath(),writer,false,true);
    if (db.file) db.parse();
    return db;
}
