module memory;
import platform.windows;

enum MiB = 1024 * 1024;
enum maxScratch = 768 * MiB;
__gshared ubyte* base;
__gshared size_t used, committed;
__gshared bool requestActive;
__gshared Handle supervisor;
__gshared string errorCode, errorMessage;
__gshared size_t errorRow;

noreturn fail(string code, string message)
{
    if (!requestActive) ExitProcess(5);
    errorCode = code;
    errorMessage = message;
    SwitchToFiber(supervisor);
    for (;;) {}
}

noreturn invalidInput(string message) { fail("INVALID_INPUT", message); }
noreturn corrupt() { fail("CORRUPT_INDEX", "Invalid index bounds or checksum."); }
noreturn tooLarge() { fail("BATCH_TOO_LARGE", "Request exceeds the batch limit."); }

void startMemory()
{
    base = cast(ubyte*) VirtualAlloc(null, maxScratch, 0x2000, 4);
    supervisor = ConvertThreadToFiber(null);
    if (!base || !supervisor) ExitProcess(5);
}

void resetMemory(size_t mark)
{
    used = mark;
    size_t keep = (mark + MiB - 1) & ~size_t(MiB - 1);
    if (committed > keep && VirtualFree(base + keep, committed - keep, 0x4000))
        committed = keep;
}

T[] alloc(T)(size_t n)
{
    if (!n) return null;
    size_t start = (used + 15) & ~size_t(15);
    auto limit = requestActive ? maxScratch-4*MiB : maxScratch;
    if (start > limit || n > (limit - start) / T.sizeof)
        fail("IO_ERROR", "Request scratch memory limit exceeded.");
    used = start + n * T.sizeof;
    if (used > committed)
    {
        size_t end = (used + MiB - 1) & ~size_t(MiB - 1);
        if (!VirtualAlloc(base + committed, end - committed, 0x1000, 4))
            fail("IO_ERROR", "Cannot allocate request memory.");
        committed = end;
    }
    auto items = (cast(T*)(base + start))[0 .. n];
    foreach (ref item; items) item = T.init;
    return items;
}

struct Vec(T)
{
    T[] data;
    size_t length;
    T[] items() { return data[0 .. length]; }
    void reserve(size_t count)
    {
        if (count <= data.length) return;
        size_t cap = data.length ? data.length * 2 : 8;
        auto next = alloc!T(count > cap ? count : cap);
        next[0 .. length] = items;
        data = next;
    }
    void add(T value)
    {
        reserve(length + 1);
        data[length++] = value;
    }
    void append(T[] values)
    {
        reserve(length + values.length);
        data[length .. length + values.length] = values[];
        length += values.length;
    }
}

struct Buffer
{
    Vec!char bytes;
    size_t length() { return bytes.length; }
    string str() { return cast(string)bytes.items; }
    void put(char c) { bytes.add(c); }
    void add(string s) { bytes.append(cast(char[])s); }
    void num(ulong n) { add(decimal(n)); }
    void patch(size_t at, ulong n, uint width = 4)
    {
        foreach (i; 0 .. width) bytes.data[at+i] = cast(char)(n >> (8*i));
    }
    void integer(ulong n, uint width = 4)
    {
        auto at = length;
        bytes.reserve(at + width);
        bytes.length += width;
        patch(at, n, width);
    }
    void field(string s) { integer(s.length); add(s); }
    void strings(string[] list)
    {
        integer(list.length);
        foreach (s; list) field(s);
    }
}

string join(Parts...)(Parts parts)
{
    size_t n;
    foreach (s; parts) n += s.length;
    auto data = alloc!char(n);
    size_t at;
    foreach (s; parts)
    {
        data[at .. at+s.length] = s[];
        at += s.length;
    }
    return cast(string)data;
}

string decimal(ulong n)
{
    auto data = alloc!char(20);
    auto i = data.length;
    do { data[--i] = cast(char)('0' + n % 10); n /= 10; } while(n);
    return cast(string)data[i .. $];
}

ulong number(string s)
{
    if (!s.length) invalidInput("Expected an unsigned integer.");
    ulong n;
    foreach (c; s)
    {
        if (c < '0' || c > '9' || n > (ulong.max - (c-'0')) / 10)
            invalidInput("Invalid unsigned integer.");
        n = n * 10 + c - '0';
    }
    return n;
}

enum digits = "0123456789abcdef";
string hex(string data)
{
    auto outBytes = alloc!char(data.length * 2);
    foreach (i, c; data)
    {
        outBytes[2*i] = digits[c >> 4];
        outBytes[2*i+1] = digits[c & 15];
    }
    return cast(string)outBytes;
}
uint nibble(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    invalidInput("Invalid hex digit.");
}
int compare(string a, string b)
{
    foreach (i; 0 .. (a.length < b.length ? a.length : b.length))
        if (a[i] != b[i]) return int(a[i]) - b[i];
    return (a.length > b.length) - (a.length < b.length);
}
bool starts(string s, string prefix)
{
    return s.length >= prefix.length && s[0 .. prefix.length] == prefix;
}
enum basis = 14695981039346656037UL;
ulong fingerprint(string s, ulong hash = basis)
{
    foreach (c; s) hash = (hash ^ c) * 1099511628211UL;
    return hash;
}
struct Map(T)
{
    struct Entry { string key; T value; }
    Entry[] slots;
    size_t count;
    Entry* locate(string key)
    {
        auto i = fingerprint(key) & (slots.length - 1);
        while (slots[i].key.length && slots[i].key != key) i = (i + 1) & (slots.length - 1);
        return &slots[i];
    }
    T* get(string key)
    {
        if (!count) return null;
        auto slot = locate(key);
        return slot.key.length ? &slot.value : null;
    }
    ref T entry(string key)
    {
        if (!key.length) invalidInput("Empty key.");
        if (count * 3 >= slots.length * 2)
        {
            auto old = slots;
            slots = alloc!Entry(old.length ? old.length*2 : 16);
            foreach (ref e; old) if (e.key.length) *locate(e.key) = e;
        }
        auto slot = locate(key);
        if (!slot.key.length) { slot.key = key; count++; }
        return slot.value;
    }
}

void swap(T)(ref T a, ref T b) { T tmp = a; a = b; b = tmp; }
void sink(alias less, T)(T[] values, size_t i)
{
    while (i * 2 + 1 < values.length)
    {
        auto k = i * 2 + 1;
        if (k + 1 < values.length && less(values[k], values[k+1])) k++;
        if (!less(values[i], values[k])) break;
        swap(values[i], values[k]);
        i = k;
    }
}
void sort(alias less, T)(T[] values)
{
    foreach_reverse (i; 0 .. values.length/2) sink!less(values, i);
    while (values.length > 1)
    {
        swap(values[0], values[$-1]);
        values = values[0 .. $-1];
        sink!less(values, 0);
    }
}
bool before(string a, string b) { return compare(a, b) < 0; }
