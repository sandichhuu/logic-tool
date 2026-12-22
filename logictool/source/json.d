module json;
import memory;

bool validUtf8(string s)
{
    size_t i;
    while (i < s.length)
    {
        uint c = s[i++];
        if (!c) return false;
        if (c < 128) continue;
        if (c < 194 || c > 244) return false;
        uint n = c < 224 ? 1 : c < 240 ? 2 : 3;
        if (i+n > s.length) return false;
        uint d = s[i];
        if ((c == 224 && d < 160) || (c == 237 && d >= 160) ||
            (c == 240 && d < 144) || (c == 244 && d >= 144)) return false;
        foreach (k; 0 .. n) if ((s[i++] & 192) != 128) return false;
    }
    return true;
}
size_t boundary(string s, size_t n)
{
    if (n >= s.length) return s.length;
    while (n && (s[n] & 192) == 128) n--;
    return n;
}
void quoted(ref Buffer b, string s)
{
    b.put('"');
    foreach (c; s)
    {
        if (c < 32) { b.add("\\u00"); b.put(digits[c>>4]); b.put(digits[c&15]); }
        else
        {
            if (c == '"' || c == '\\') b.put('\\');
            b.put(c);
        }
    }
    b.put('"');
}
void array(ref Buffer b, string[] values)
{
    b.put('[');
    foreach (i, s; values) { if (i) b.put(','); b.quoted(s); }
    b.put(']');
}
void codepoint(ref Buffer b, uint c)
{
    if (!c) invalidInput("NUL is not allowed.");
    if (c < 128) { b.put(cast(char)c); return; }
    if (c < 2048) b.put(cast(char)(192 | c >> 6));
    else
    {
        if (c < 65536) b.put(cast(char)(224 | c >> 12));
        else
        {
            b.put(cast(char)(240 | c >> 18));
            b.put(cast(char)(128 | (c >> 12 & 63)));
        }
        b.put(cast(char)(128 | (c >> 6 & 63)));
    }
    b.put(cast(char)(128 | (c & 63)));
}
struct Value
{
    char kind;
    string key, value, raw;
    Value* child, next;
    size_t count;
    Value* find(string name)
    {
        for (auto p = child; p; p = p.next) if (p.key == name) return p;
        return null;
    }
    Value* require(string name, char type)
    {
        auto p = find(name);
        if (!p || p.kind != type) invalidInput(join("Missing or invalid field ", name, "."));
        return p;
    }
    string text(string name, size_t limit, bool required = true)
    {
        if (!required && !find(name)) return null;
        auto s = require(name, '"').value;
        if (!s.length || s.length > limit) invalidInput(join("Invalid length for ", name, "."));
        return s;
    }
    void fields(string[] allowed...)
    {
        if (kind != '{') invalidInput("Expected an object.");
        for (auto p = child; p; p = p.next)
        {
            bool ok;
            foreach (name; allowed) if (name == p.key) ok = true;
            if (!ok) invalidInput(join("Unknown field ", p.key, "."));
        }
    }
}
struct Parser
{
    string data;
    size_t at;
    string* requestId;
    size_t batchRows, batchBytes;
    char peek() { return at == data.length ? '\0' : data[at]; }
    void spaces()
    {
        while (peek == ' ' || peek == '\t' || peek == '\n' || peek == '\r') at++;
    }
    bool take(char c)
    {
        if (peek != c) return false;
        at++;
        return true;
    }
    void expect(char c) { if (!take(c)) invalidInput("Malformed JSON."); }
    uint escape()
    {
        if (at + 4 > data.length) invalidInput("Incomplete Unicode escape.");
        uint cp;
        foreach (i; 0 .. 4) cp = cp*16 + nibble(data[at++]);
        return cp;
    }
    string literal()
    {
        expect('"');
        auto start = at;
        Buffer b;
        while (peek != '"')
        {
            if (peek < 32) invalidInput("Invalid JSON string.");
            if (peek != '\\') { at++; continue; }
            b.add(data[start .. at++]);
            if (at == data.length) invalidInput("Incomplete escape.");
            auto c = data[at++];
            switch (c)
            {
                case '"', '\\', '/': b.put(c); break;
                case 'b': b.put('\b'); break;
                case 'f': b.put('\f'); break;
                case 'r': b.put('\r'); break;
                case 'n': b.put('\n'); break;
                case 't': b.put('\t'); break;
                case 'u':
                    uint cp = escape();
                    if (cp >= 0xd800 && cp < 0xdc00)
                    {
                        expect('\\'); expect('u');
                        uint low = escape();
                        if (low < 0xdc00 || low > 0xdfff) invalidInput("Invalid surrogate.");
                        cp = 65536 + (cp - 0xd800)*1024 + low - 0xdc00;
                    }
                    else if (cp >= 0xdc00 && cp <= 0xdfff) invalidInput("Invalid surrogate.");
                    b.codepoint(cp);
                    break;
                default: invalidInput("Unknown escape.");
            }
            start = at;
        }
        auto part = data[start .. at];
        at++;
        if (b.length) { b.add(part); part = b.str; }
        if (!validUtf8(part)) invalidInput("Invalid UTF-8 or embedded NUL.");
        return part;
    }
    void integerDigits()
    {
        auto start = at;
        while (peek >= '0' && peek <= '9') at++;
        if (start == at) invalidInput("Invalid JSON number.");
    }
    Value* parse(uint depth = 0, bool params = false, bool batch = false)
    {
        if (depth > 16) invalidInput("JSON nesting limit exceeded.");
        spaces();
        auto start = at;
        auto v = alloc!Value(1).ptr;
        v.kind = peek;
        if (take('{') || take('['))
        {
            bool object = v.kind == '{';
            char end = object ? '}' : ']';
            spaces();
            auto tail = &v.child;
            if (!take(end)) while (true)
            {
                string name;
                if (object)
                {
                    spaces();
                    name = literal();
                    if (v.find(name)) invalidInput("Duplicate JSON field.");
                    spaces();
                    expect(':');
                }
                v.count++;
                if (batch && !object)
                {
                    errorRow = v.count;
                    if (++batchRows > 1000) tooLarge();
                }
                if (v.count > 1024) tooLarge();
                bool envelopeField = requestId && depth == 0 && object;
                bool rows = params && (name == "blocks" || name == "files" || name == "inspected");
                auto item = parse(depth+1,envelopeField && name == "params",rows);
                if (envelopeField && name == "id") *requestId = item.raw;
                item.key = name;
                *tail = item;
                tail = &item.next;
                spaces();
                if (batch && !object && batchBytes + at-start+1 > 8*MiB) tooLarge();
                if (take(end)) break;
                expect(',');
            }
            if (batch && !object)
            {
                batchBytes += at-start;
                errorRow = 0;
            }
        }
        else if (peek == '"') v.value = literal();
        else if (starts(data[at .. $], "true") || starts(data[at .. $], "null")) at += 4;
        else if (starts(data[at .. $], "false")) at += 5;
        else
        {
            v.kind = '#';
            take('-');
            if (!take('0')) integerDigits();
            if (take('.')) integerDigits();
            if (take('e') || take('E')) { if (!take('+')) take('-'); integerDigits(); }
        }
        v.raw = data[start .. at];
        return v;
    }
}
Value* decode(string data, string* requestId = null)
{
    Parser p = Parser(data,0,requestId);
    auto v = p.parse();
    p.spaces();
    if (p.at != data.length) invalidInput("Trailing JSON data.");
    return v;
}
