module cli;
import memory;
import json;
import block;
import platform.os;

enum maxBatch = 8 * MiB;
struct Inspection { string path, version_; }
enum SearchField : uint
{
    id = 1, title = 2, summary = 4, scriptCount = 8, scripts = 16,
    defaults = id | title | summary | scriptCount
}
struct Request
{
    string method, id, query, path, feature, from, to, cursor;
    string script;
    size_t startLine, lineCount;
    string[] ids;
    uint searchFields = SearchField.defaults;
    bool namespace, full, conditional;
    ulong expected;
    size_t limit;
    Block[] blocks;
    Inspection[] inspected;
    bool writer()
    {
        return method == "init" || method == "init-skills" || method == "upsert" || method == "remove" || method == "review" ||
               method == "checkpoint" || method == "rename" || method == "compact";
    }
}
string[] names(Value* value, size_t maxCount)
{
    Vec!string result;
    Map!bool seen;
    void add(string name)
    {
        if (!name.length || result.items.length == maxCount || seen.get(name))
            invalidInput("Empty, duplicate or too many list entries.");
        seen.entry(name) = true;
        result.add(name);
    }
    if (value.kind == '"')
    {
        size_t start;
        foreach (i; 0 .. value.value.length+1)
        {
            if (i != value.value.length && value.value[i] != ',') continue;
            add(value.value[start .. i]);
            start = i+1;
        }
    }
    else if (value.kind == '[')
    {
        for (auto entry = value.child; entry; entry = entry.next)
        {
            if (entry.kind != '"') invalidInput("Expected a list of strings.");
            add(entry.value);
        }
    }
    else invalidInput("Expected a list of strings.");
    if (!result.items.length) invalidInput("Expected a nonempty list.");
    return result.items;
}
__gshared bool jsonMode, serving;
__gshared string requestId;

Value* lines(string path, ref size_t totalRows, ref size_t totalBytes)
{
    auto input = path == "-" ? standardInput() : openFile(path);
    Buffer pending;
    char[16384] chunk = void;
    auto rows = alloc!Value(1).ptr;
    rows.kind = '[';
    auto tail = &rows.child;
    while (true)
    {
        uint n = read(input,chunk[]);
        size_t start;
        while (start < n || (!n && pending.length))
        {
            errorRow = rows.count+1;
            size_t end = start;
            while (end < n && chunk[end] != '\n') end++;
            totalBytes += end-start + (end < n ? 1 : 0);
            if (totalBytes > maxBatch || totalRows >= 1000) tooLarge();
            pending.add(cast(string)chunk[start .. end]);
            if (pending.length > 256*1024+1) invalidInput("Row exceeds 256 KiB.");
            if (n && end == n) break;
            auto line = pending.str;
            if (line.length && line[$-1] == '\r') line = line[0 .. $-1];
            if (line.length > 256*1024) invalidInput("Row exceeds 256 KiB.");
            auto v = decode(line);
            *tail = v;
            tail = &v.next;
            totalRows++;
            rows.count++;
            pending = Buffer.init;
            start = end+1;
        }
        if (!n) break;
    }
    errorRow = 0;
    return rows;
}
Request parameters(string method, Value* p)
{
    Request r;
    r.method = method;
    r.limit = method == "search" ? 10 : 100;
    switch (method)
    {
        case "init", "init-skills", "status", "update": p.fields(); break;
        case "changes": p.fields("cursor","limit","full"); break;
        case "show": p.fields("id","ids","script","startLine","lineCount"); break;
        case "debug": p.fields("id","feature"); break;
        case "search": p.fields("query","feature","path","limit","cursor","select"); break;
        case "related": p.fields("path","limit","cursor"); break;
        case "remove": p.fields("id","ifRevision","inspected"); break;
        case "compact", "checkpoint": p.fields("ifRevision"); break;
        case "review": p.fields("files","ifRevision"); break;
        case "upsert": p.fields("blocks","ifRevision","inspected"); break;
        case "lint": p.fields("blocks"); break;
        case "rename": p.fields("from","to","scope","feature","ifRevision"); break;
        default: invalidInput("Unknown command.");
    }
    if (auto ids = p.find("ids"))
    {
        if (p.find("id")) invalidInput("Use either id or ids.");
        r.ids = names(ids,32);
        foreach (id; r.ids) checkId(id);
    }
    else if (p.find("id") || method == "show" || method == "remove") r.id = checkId(p.text("id",128));
    if (p.find("script") || p.find("startLine") || p.find("lineCount"))
    {
        if (r.ids.length || !p.find("startLine"))
            invalidInput("Source excerpts require one block ID and a start line.");
        if (p.find("script")) r.script = normalize(p.text("script",4096));
        auto start = number(p.require("startLine",'#').raw);
        auto count = p.find("lineCount") ? number(p.require("lineCount",'#').raw) : 40;
        if (!start || start > uint.max || !count || count > 200)
            invalidInput("Expected a positive 32-bit start line and a line count between 1 and 200.");
        r.startLine = cast(size_t)start;
        r.lineCount = cast(size_t)count;
    }
    if (p.find("path") || method == "related") r.path = normalize(p.text("path",4096));
    if (method == "search") r.query = p.text("query",4096);
    if (auto select = p.find("select"))
    {
        r.searchFields = 0;
        foreach (name; names(select,5))
        {
            switch (name)
            {
                case "id": r.searchFields |= SearchField.id; break;
                case "title": r.searchFields |= SearchField.title; break;
                case "summary": r.searchFields |= SearchField.summary; break;
                case "scriptCount": r.searchFields |= SearchField.scriptCount; break;
                case "scripts": r.searchFields |= SearchField.scripts; break;
                default: invalidInput("Unknown search field.");
            }
        }
    }
    r.feature = p.text("feature",256,false);
    r.cursor = p.text("cursor",65536,false);
    if (p.find("limit")) r.limit = number(p.require("limit",'#').raw);
    if (!r.limit || r.limit > 500) invalidInput("Limit must be between 1 and 500.");
    if (auto full = p.find("full"))
    {
        if (full.kind != 't' && full.kind != 'f') invalidInput("Expected a boolean.");
        r.full = full.kind == 't';
    }
    if (method == "rename")
    {
        r.from = checkId(p.text("from",128));
        r.to = checkId(p.text("to",128));
        auto mode = p.text("scope",16,false);
        r.namespace = mode == "namespace";
        if (mode.length && !r.namespace && mode != "block") invalidInput("Invalid rename scope.");
        if (r.from == r.to) invalidInput("Identical rename names.");
    }
    r.conditional = p.find("ifRevision") !is null;
    if (r.conditional || method == "rename" || method == "review" || method == "checkpoint" || p.find("inspected"))
        r.expected = number(p.require("ifRevision",'#').raw);
    size_t bytes, count;
    if (method == "upsert" || method == "lint")
    {
        auto rows = p.require("blocks",'[');
        count = rows.count;
        bytes = rows.raw.length;
        if (!count) invalidInput("Expected blocks.");
        if (count > 1000 || bytes > maxBatch) tooLarge();
        r.blocks = alloc!Block(count);
        Map!bool ids;
        for (auto v = rows.child; v; v = v.next)
        {
            ++errorRow;
            auto b = parseBlock(v,method == "lint");
            if (ids.get(b.id)) invalidInput("Duplicate block ID.");
            ids.entry(b.id) = true;
            r.blocks[errorRow-1] = b;
        }
        errorRow = 0;
    }
    if (method == "review" || p.find("inspected"))
    {
        auto rows = p.require(method == "review" ? "files" : "inspected",'[');
        if (!rows.count) invalidInput("Expected file versions.");
        if (count + rows.count > 1000 || bytes + rows.raw.length > maxBatch) tooLarge();
        r.inspected = alloc!Inspection(rows.count);
        Map!bool paths;
        for (auto v = rows.child; v; v = v.next)
        {
            ++errorRow;
            v.fields("path","version");
            auto path = normalize(v.text("path",4096));
            if (paths.get(path)) invalidInput("Duplicate path.");
            paths.entry(path) = true;
            r.inspected[errorRow-1] = Inspection(path,v.text("version",128));
        }
        errorRow = 0;
    }
    return r;
}
Request api(string line)
{
    auto envelope = decode(line,&requestId);
    envelope.fields("id","method","params");
    if (!requestId.length) invalidInput("Missing request ID.");
    return parameters(envelope.text("method",32), envelope.require("params",'{'));
}
Request commandLine(string[] args)
{
    string method, dir;
    bool stdio;
    Value params;
    params.kind = '{';
    size_t position, totalRows, totalBytes;
    foreach (a; args) if (a == "--json") jsonMode = true;
    for (size_t i; i < args.length; i++)
    {
        auto a = args[i];
        if (a == "--json") continue;
        if (a == "--stdio") { stdio = true; continue; }
        auto v = alloc!Value(1).ptr;
        v.kind = '"';
        if (starts(a,"--"))
        {
            v.key = a[2 .. $];
            if (a == "--full") v.kind = 't';
            else
            {
                if (++i == args.length || !args[i].length) invalidInput("Missing flag value.");
                v.value = args[i];
                if (a == "--root")
                {
                    if (dir.length) invalidInput("Duplicate root.");
                    dir = v.value;
                    continue;
                }
                if (a == "--limit" || a == "--if-revision" || a == "--start-line" || a == "--line-count")
                {
                    if (a == "--if-revision") v.key = "ifRevision";
                    if (a == "--start-line") v.key = "startLine";
                    if (a == "--line-count") v.key = "lineCount";
                    v.kind = '#';
                    v.raw = v.value;
                }
                else if (a == "--file" || a == "--inspected")
                {
                    if (a == "--file" && method != "review" && method != "upsert" && method != "lint" ||
                        a == "--inspected" && method != "upsert" && method != "remove")
                        invalidInput("Unexpected file flag.");
                    v = lines(v.value,totalRows,totalBytes);
                    v.key = a == "--inspected" ? "inspected" : method == "review" ? "files" : "blocks";
                }
                else if (a != "--feature" && a != "--path" && a != "--scope" && a != "--cursor" &&
                         a != "--id" && a != "--ids" && a != "--select" && a != "--script")
                    invalidInput("Unknown flag.");
            }
        }
        else if (!method.length) { method = a; continue; }
        else
        {
            v.value = a;
            if (position >= (method == "rename" ? 2 : 1)) invalidInput("Too many arguments.");
            switch (method)
            {
                case "show", "remove": v.key = "id"; break;
                case "search": v.key = "query"; break;
                case "related": v.key = "path"; break;
                case "rename": v.key = position ? "to" : "from"; break;
                default: invalidInput("Unexpected argument.");
            }
            position++;
        }
        if (params.find(v.key)) invalidInput("Duplicate argument.");
        v.next = params.child;
        params.child = v;
    }
    root = absolute(dir.length ? dir : ".");
    if (method == "serve" && stdio)
    {
        params.fields();
        serving = true;
        return Request.init;
    }
    if (stdio || method == "serve") invalidInput("Use serve --stdio.");
    return parameters(method, &params);
}
int exitCode(string code)
{
    switch (code)
    {
        case "INVALID_INPUT","BATCH_TOO_LARGE": return 2;
        case "INDEX_MISSING","BLOCK_MISSING": return 3;
        case "BUSY","REVISION_CONFLICT","STALE_CURSOR","FILES_CHANGED","ID_CONFLICT": return 4;
        case "GIT_ERROR","GIT_UNAVAILABLE": return 6;
        default: return 5;
    }
}
