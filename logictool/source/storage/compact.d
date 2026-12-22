module storage.compact;
import memory;
import block;
import platform.os;
import storage.format;
import storage.records;
import storage.commit;
import scan;
import index.postings : RunBudget;

void maintain(ref Publication tx, ref Index db)
{
    if (db.segments.length < 32) return;
    size_t start;
    while (start < db.segments.length)
    {
        auto level = db.segments[start].level;
        size_t stop = start, bytes, rows, terms;
        while (stop < db.segments.length && stop-start < 8)
        {
            auto segment = &db.segments[stop];
            if (segment.level != level || bytes + segment.length > 12*MiB) break;
            rows += segment.table(Table.numbers).length;
            if (rows >= RunBudget.maxRecords) break;
            terms += segment.table(Table.terms).length;
            if (terms >= RunBudget.maxWords) break;
            bytes += segment.length;
            stop++;
        }
        if (stop-start < 4) { start = stop > start ? stop : start+1; continue; }
        tx.segments.reserve(tx.segments.length+1);
        auto mark = used;
        Vec!Change run;
        RunBudget budget;
        Map!bool seen;
        Vec!FileState files;
        foreach (i; start .. stop)
        {
            auto records = db.segments[i].table(Table.numbers);
            foreach (k; 0 .. records.length)
            {
                auto r = records.row(k);
                auto id = r.integer();
                if (!db.latest(id,i)) continue;
                auto loc = location(r);
                run.add(Change(id,loc.deleted ? Block.init : loc.read(),loc.deleted));
                budget.include(run.items[$-1]);
                if (budget.full) break;
            }
            if (budget.full) break;
            auto states = db.segments[i].table(Table.files);
            foreach (k; 0 .. states.length)
            {
                auto path = states.row(k).field();
                if (!seen.get(path))
                {
                    seen.entry(path) = true;
                    files.add(db.fileState(path));
                }
            }
        }
        if (budget.full)
        {
            used = mark;
            start = stop;
            continue;
        }
        foreach (i; stop .. db.segments.length) tx.segments.data[i-stop+start] = db.segments[i];
        tx.segments.length -= stop-start;
        tx.append(run.items,files.items,level+1);
        used = mark;
        break;
    }
}
void compact(ref Index db, ref Buffer result)
{
    auto beforeSize = info(db.file).length;
    Publication tx;
    tx.begin(db,true);
    ulong live;
    size_t segment, row;
    while (segment < db.segments.length)
    {
        tx.segments.reserve(tx.segments.length+1);
        auto mark = used;
        Vec!Change run;
        RunBudget budget;
        while (segment < db.segments.length && !budget.full)
        {
            auto records = db.segments[segment].table(Table.numbers);
            if (row >= records.length) { segment++; row = 0; continue; }
            auto r = records.row(row++);
            auto id = r.integer();
            if (!db.latest(id,segment)) continue;
            auto loc = location(r);
            if (loc.deleted) continue;
            run.add(Change(id,loc.read()));
            budget.include(run.items[$-1]);
            live++;
        }
        tx.append(run.items,null,1);
        used = mark;
    }
    if (live != db.count) corrupt();
    auto paths = db.knownPaths();
    while (paths.length)
    {
        tx.segments.reserve(tx.segments.length+1);
        auto mark = used;
        Vec!FileState files;
        auto n = paths.length > 10000 ? 10000 : paths.length;
        foreach (path; paths[0 .. n])
        {
            auto state = db.fileState(path);
            if (state.version_ == "deleted" && !state.pending && !state.receiptVersion.length && !state.dirty) continue;
            files.add(state);
        }
        tx.append(null,files.items,1);
        used = mark;
        paths = paths[n .. $];
    }
    tx.finish(db,false);
    result.add(",\"bytesBefore\":"); result.num(beforeSize);
    result.add(",\"bytesAfter\":"); result.num(db.size);
}
