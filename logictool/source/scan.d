module scan;
import git;
import memory;
import cli;
import block;
import json;
import cursor;
import platform.os;
import storage.format;
import storage.records;
import index.postings;

noreturn changed(string path)
{
    fail("FILES_CHANGED",join("Review required for ",path,"."));
}
string observe(string path, string previous = null, bool force = true)
{
    if (!regular(path)) return "deleted";
    auto name = local(path);
    foreach (attempt; 0 .. 3)
    {
        auto file = openFile(name,false,false,true);
        if (!file) return "deleted";
        auto first = info(file);
        auto meta = join(decimal(first.length),"-",decimal(first.stamp),"-");
        if (!force && starts(previous,meta)) { close(file); return previous; }
        char[65536] buffer = void;
        ulong hash = basis, size;
        while (true)
        {
            auto n = read(file,buffer[]);
            if (!n) break;
            hash = fingerprint(cast(string)buffer[0 .. n],hash);
            size += n;
        }
        auto last = info(file);
        close(file);
        if (last.length == first.length && last.stamp == first.stamp && size == last.length)
            return join(meta,decimal(hash));
    }
    changed(path);
}
string content(string v)
{
    foreach_reverse (i; 0 .. v.length) if (v[i] == '-') return v[i+1 .. $];
    return v;
}
bool differs(string previous, string current)
{
    return previous != current && content(previous) != content(current);
}
bool needsReview(ref FileState state, string current)
{
    if (state.refreshing) return true;
    return state.absent ? current != "deleted" : differs(state.version_,current);
}
string[] knownPaths(ref Index db)
{
    Map!bool seen;
    Vec!string list;
    foreach_reverse (ref segment; db.segments)
    {
        auto table = segment.table(Table.files);
        foreach (i; 0 .. table.length)
        {
            auto path = table.row(i).field();
            if (!seen.get(path)) { seen.entry(path) = true; list.add(path); }
        }
    }
    sort!before(list.items);
    return list.items;
}
struct FileChange
{
    string path, kind, version_;
}
struct Scan
{
    string head;
    Vec!FileChange pending;
    Vec!FileState baseline;
    void collect(ref Index db, bool full, bool checkpoint, string after = null, size_t limit = 1)
    {
        head = currentHead();
        auto paths = worktree();
        paths.includeFiles(db.head,head,full);
        foreach (path; db.knownPaths)
        {
            if (excluded(path)) continue;
            auto state = db.fileState(path);
            if (!full && !state.absent && !paths.get(path))
            {
                auto actual = canonicalFile(path);
                if (actual != path)
                {
                    paths.entry(path);
                    if (actual.length) paths.entry(actual);
                }
            }
            if (full || state.dirty || state.pending || state.receiptVersion.length) paths.entry(path);
        }
        Vec!string sorted;
        foreach (ref e; paths.slots) if (e.key.length && before(after,e.key)) sorted.add(e.key);
        sort!before(sorted.items);
        foreach (path; sorted.items)
        {
            auto info = *paths.get(path);
            auto state = db.fileState(path);
            auto previous = state.version_;
            auto current = observe(path,previous,full || checkpoint || info.dirty || state.pending);
            bool absent = state.absent;
            bool missingScript = absent && current == "deleted" && state.pending && db.owners(path).length;
            if (info.conflict || missingScript || state.needsReview(current))
            {
                if (checkpoint) changed(path);
                pending.add(FileChange(path,current == "deleted" ? "deleted" : absent ? "added" : "modified",current));
                if (pending.length > limit) break;
            }
            else if (checkpoint && (state.pending || state.dirty != info.dirty || state.receiptVersion.length))
            {
                baseline.add(FileState(path,current,null,info.dirty));
            }
        }
        if (checkpoint && head != currentHead()) changed("HEAD");
    }
}
void changes(ref Index db, ref Request req, ref Buffer result)
{
    Page page;
    page.begin(req,db.revision);
    Scan scan;
    scan.collect(db,req.full,false,page.after.name,req.limit);
    result.add(",\"files\":[");
    Key last;
    foreach (i,ref f; scan.pending.items)
    {
        if (i == req.limit) break;
        if (i) result.put(',');
        result.add("{\"path\":"); result.quoted(f.path);
        result.add(",\"kind\":"); result.quoted(f.kind);
        result.add(",\"version\":"); result.quoted(f.version_);
        result.add(",\"blockIds\":"); result.array(db.related(f.path));
        result.put('}');
        last.name = f.path;
    }
    result.put(']');
    page.finish(result,scan.pending.length > req.limit,last);
}
struct Freshness
{
    Map!bool paths;
    void include(string[] list)
    {
        foreach (path; list) paths.entry(path);
    }
    void verify(ref Index db)
    {
        pathQuery(paths,true);
        foreach (ref e; paths.slots)
        {
            if (!e.key.length || e.value) continue;
            auto state = db.fileState(e.key);
            auto version_ = observe(e.key);
            e.value = version_ == "deleted" || state.needsReview(version_);
        }
    }
    bool status(ref Buffer result, string id, string[] scripts, ref Vec!string warnings, bool afterField = true)
    {
        Vec!string stale;
        foreach (path; scripts) if (*paths.get(path)) stale.add(path);
        if (afterField) result.put(',');
        if (!stale.length) { result.add("\"status\":\"verified\""); return true; }
        warnings.add(id);
        result.add("\"status\":\"deprecated\",\"changedPaths\":");
        result.array(stale.items);
        if (!jsonMode && !serving)
        {
            Buffer message;
            message.add("WARNING: deprecated "); message.add(id);
            message.put(' '); message.array(stale.items); message.put('\n');
            print(message.str,true);
        }
        return false;
    }
}
void emitWarnings(ref Buffer result, string[] warnings)
{
    result.add(",\"warnings\":[");
    if (warnings.length)
    {
        result.add("{\"code\":\"deprecated\",\"blockIds\":");
        result.array(warnings);
        result.put('}');
    }
    result.put(']');
}
