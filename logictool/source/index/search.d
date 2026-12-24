module index.search;
import memory;
import cli;
import block;
import cursor;
import json;
import scan;
import platform.os;
import index.postings;
import index.tokenize;
import storage.format;
import storage.records;

struct Candidate
{
    Key key;
    Location loc;
}
bool higher(Candidate a, Candidate b) { return better(a.key,b.key); }
struct Ranking
{
    Candidate[] heap;
    size_t count;
    Page page;
    void offer(Candidate c)
    {
        if (page.after.name.length && !better(page.after,c.key)) return;
        if (count == heap.length)
        {
            if (!higher(c,heap[0])) return;
            heap[0] = c;
            sink!higher(heap,0);
            return;
        }
        auto i = count++;
        heap[i] = c;
        while (i && higher(heap[(i-1)/2],heap[i]))
        {
            swap(heap[i],heap[(i-1)/2]);
            i = (i-1)/2;
        }
    }
    void rank(ref Index db, ref Request req)
    {
        heap = alloc!Candidate(req.limit+1);
        Map!ubyte terms;
        if (req.method == "search")
        {
            tokenize(req.query,1,terms);
            if (!terms.count || terms.count > 32) invalidInput("Expected 1 to 32 search terms.");
        }
        ulong exact = req.query.length ? db.resolve(req.query) : 0;
        Vec!string keys;
        foreach (ref e; terms.slots) if (e.key.length) keys.add(e.key);
        sort!before(keys.items);
        Buffer normalized;
        normalized.integer(exact,8);
        normalized.strings(keys.items);
        page.begin(req,db.revision,normalized.str);
        foreach (i,ref segment; db.segments)
        {
            List[34] lists;
            size_t[34] positions;
            size_t n;
            foreach (key; keys.items) lists[n++] = segment.lookup(Table.terms,key);
            if (req.feature.length) lists[n++] = segment.lookup(Table.features,req.feature);
            if (req.path.length) lists[n++] = segment.lookup(Table.paths,req.path);
            foreach (k; 1 .. n) if (lists[k].count < lists[0].count) swap(lists[k],lists[0]);
            size_t at;
            while (at < lists[0].count)
            {
                auto id = lists[0].id(at);
                uint score = lists[0].weight(at);
                bool matched = true;
                foreach (k; 1 .. n)
                {
                    auto p = positions[k] = lists[k].advance(positions[k],id);
                    if (p == lists[k].count) { at = lists[0].count; matched = false; break; }
                    auto other = lists[k].id(p);
                    if (other != id) { at = lists[0].advance(at,other); matched = false; break; }
                    score += lists[k].weight(p);
                }
                if (!matched) continue;
                at++;
                if (!db.latest(id,i)) continue;
                Reader row;
                if (!db.numberRow(id,i,row)) corrupt();
                auto loc = location(row);
                if (loc.deleted) corrupt();
                offer(Candidate(Key(loc.id,score + (id == exact ? 1024 : 0)),loc));
            }
        }
        heap = heap[0 .. count];
        sort!higher(heap);
    }
}
void search(ref Index db, ref Request req, ref Buffer result)
{
    Ranking ranking;
    auto start = microseconds();
    ranking.rank(db,req);
    auto ranked = microseconds();
    bool more = ranking.count > req.limit;
    auto hits = ranking.heap[0 .. more ? req.limit : ranking.count];
    if (req.method == "related")
    {
        result.add(",\"ids\":[");
        foreach (i,ref h; hits) { if (i) result.put(','); result.quoted(h.key.name); }
        result.put(']');
    }
    else
    {
        Freshness freshness;
        auto summaries = alloc!Summary(hits.length);
        foreach (i,ref h; hits)
        {
            summaries[i] = h.loc.preview();
            freshness.include(summaries[i].paths);
        }
        auto check = microseconds();
        freshness.verify(db);
        auto verified = microseconds();
        if (profiling())
            print(join("ranking_us=",decimal(ranked-start)," freshness_us=",decimal(verified-check),"\n"),true);
        Vec!string warnings;
        result.add(",\"hits\":[");
        foreach (i,ref s; summaries)
        {
            if (i) result.put(',');
            result.put('{');
            bool includeId = (req.searchFields & SearchField.id) != 0;
            if (includeId)
            {
                result.add("\"id\":"); result.quoted(s.id);
            }
            if (freshness.status(result,s.id,s.paths,warnings,includeId))
            {
                if (req.searchFields & SearchField.title)
                {
                    result.add(",\"title\":"); result.quoted(s.title);
                }
                if (req.searchFields & SearchField.summary)
                {
                    result.add(",\"summary\":"); result.quoted(s.summary);
                }
                if (req.searchFields & SearchField.scriptCount)
                {
                    result.add(",\"scriptCount\":"); result.num(s.paths.length);
                }
                if (req.searchFields & SearchField.scripts)
                {
                    result.add(",\"scripts\":"); result.array(s.paths);
                }
            }
            result.put('}');
        }
        result.put(']');
        result.emitWarnings(warnings.items);
    }
    ranking.page.finish(result,more,more ? hits[$-1].key : Key.init);
}
private void emitExcerpt(ref Request req, ref Block block, ref Buffer result)
{
    auto path = req.script;
    if (!path.length && block.scripts.length == 1) path = block.scripts[0];
    bool indexed;
    foreach (script; block.scripts) if (script == path) indexed = true;
    if (!indexed) invalidInput("Specify an indexed script with --script.");
    if (!regular(path)) changed(path);
    auto file = openFile(local(path),false,false,true);
    if (!file) changed(path);
    auto beforeRead = info(file);
    Buffer excerpt;
    char[16384] chunk = void;
    size_t lines;
    ulong line = 1;
    while (lines < req.lineCount)
    {
        auto count = read(file,chunk[]);
        if (!count) break;
        foreach (c; chunk[0 .. count])
        {
            if (line >= req.startLine)
            {
                if (excerpt.length == 16*1024) invalidInput("Excerpt exceeds 16 KiB. Request fewer lines.");
                excerpt.put(c);
                if (c == '\n' && ++lines == req.lineCount) break;
            }
            if (c == '\n') line++;
        }
    }
    auto afterRead = info(file);
    close(file);
    if (beforeRead.length != afterRead.length || beforeRead.stamp != afterRead.stamp) changed(path);
    if (excerpt.length && excerpt.str[$-1] != '\n') lines++;
    if (!validUtf8(excerpt.str)) invalidInput("Excerpt must be UTF-8 text.");
    result.add(",\"path\":"); result.quoted(path);
    result.add(",\"startLine\":"); result.num(req.startLine);
    result.add(",\"lineCount\":"); result.num(lines);
    result.add(",\"content\":"); result.quoted(excerpt.str);
}
void show(ref Index db, ref Request req, ref Buffer result)
{
    auto ids = req.ids.length ? req.ids : (&req.id)[0 .. 1];
    auto blocks = alloc!Block(ids.length);
    Freshness freshness;
    foreach (i,id; ids)
    {
        auto n = db.resolve(id);
        if (!n) fail("BLOCK_MISSING",req.ids.length ? join("Unknown block ID: ",id,".") : "Unknown block ID.");
        blocks[i] = db.record(n).read();
        freshness.include(blocks[i].scripts);
    }
    freshness.verify(db);
    Vec!string warnings;
    if (req.startLine)
    {
        auto block = &blocks[0];
        result.add(",\"id\":"); result.quoted(block.id);
        if (freshness.status(result,block.id,block.scripts,warnings)) emitExcerpt(req,*block,result);
        result.emitWarnings(warnings.items);
        return;
    }
    if (req.ids.length) result.add(",\"blocks\":[");
    foreach (i,ref b; blocks)
    {
        if (req.ids.length)
        {
            if (i) result.put(',');
            result.add("{\"block\":");
        }
        else result.add(",\"block\":");
        b.emit(result);
        freshness.status(result,b.id,b.scripts,warnings);
        if (req.ids.length) result.put('}');
    }
    if (req.ids.length) result.put(']');
    result.emitWarnings(warnings.items);
}
