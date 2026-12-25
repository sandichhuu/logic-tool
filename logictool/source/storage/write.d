module storage.write;
import memory;
import block;
import cli;
import storage.format;
import storage.records;
import storage.commit;
import review;
import index.postings : RunBudget;

struct Counts { size_t inserted, updated, unchanged; }
Counts update(ref Index db, ref Request req)
{
    validateFiles(req);
    validateInspection(req.inspected);
    Counts counts;
    Vec!Change changes, submitted;
    if (req.method == "remove")
    {
        auto number = db.resolve(req.id);
        if (!number) fail("BLOCK_MISSING","Unknown block ID.");
        auto deletion = Change(number,Block.init,true);
        changes.add(deletion);
        submitted.add(deletion);
        db.count--;
    }
    else foreach (ref b; req.blocks)
    {
        auto number = db.resolve(b.id);
        if (number)
        {
            auto old = db.record(number).read();
            if (!b.replacesMemories) b.memories = old.memories;
            submitted.add(Change(number,b));
            if (old.same(b)) { counts.unchanged++; continue; }
            counts.updated++;
        }
        else
        {
            number = db.nextId + counts.inserted++;
            submitted.add(Change(number,b));
            db.count++;
        }
        changes.add(Change(number,b));
    }
    auto files = receipts(db,req.inspected,submitted.items,changes.items);
    if (!changes.length && !files.length) return counts;
    db.nextId += counts.inserted;
    db.ready = false;
    Publication tx;
    tx.begin(db);
    tx.appendBatch(changes.items,files);
    tx.finish(db);
    return counts;
}
size_t rename(ref Index db, ref Request req)
{
    auto prefix = join(req.from,".");
    Vec!ulong matches;
    foreach (i,ref segment; db.segments)
    {
        auto names = segment.table(Table.names);
        for (auto k = names.lower(req.from); k < names.length; k++)
        {
            auto row = names.row(k);
            auto id = row.field(128);
            if (id != req.from && (!req.namespace || !starts(id,prefix)))
            {
                if (!req.namespace || !starts(id,req.from)) break;
                continue;
            }
            auto number = row.integer();
            if (!db.latest(number,i)) continue;
            auto mark = used;
            auto target = checkId(join(req.to,id[req.from.length .. $]));
            if (db.resolve(target)) fail("ID_CONFLICT",join("Occupied destination ",target,"."));
            used = mark;
            matches.add(number);
        }
    }
    if (!matches.length) fail("BLOCK_MISSING","No matching IDs.");
    sort!((a,b) => a < b)(matches.items);
    Publication tx;
    tx.begin(db);
    if (matches.length > 1) tx.stageRuns();
    size_t i;
    while (i < matches.length)
    {
        tx.segments.reserve(tx.segments.length+1);
        auto mark = used;
        Vec!Change run;
        RunBudget budget;
        while (i < matches.length && !budget.full)
        {
            auto n = matches.data[i++];
            auto b = db.record(n).read();
            b.id = join(req.to,b.id[req.from.length .. $]);
            if (req.feature.length) b.feature = req.feature;
            run.add(Change(n,b));
            budget.include(run.items[$-1]);
        }
        tx.append(run.items);
        used = mark;
    }
    db.ready = false;
    tx.finish(db);
    return matches.length;
}
