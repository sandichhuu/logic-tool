module review;
import memory;
import git;
import block;
import cli;
import scan;
import index.postings;
import storage.format;
import storage.records;
import storage.commit;

bool has(T)(T[] items, T needle)
{
    foreach (item; items) if (item == needle) return true;
    return false;
}
bool containsId(ulong[] sorted, ulong id)
{
    size_t first, end = sorted.length;
    while (first < end)
    {
        auto mid = (first+end)/2;
        if (sorted[mid] < id) first = mid+1;
        else end = mid;
    }
    return first < sorted.length && sorted[first] == id;
}
ulong[] uniqueIds(ulong[] ids)
{
    sort!((a,b) => a < b)(ids);
    size_t count;
    foreach (id; ids) if (!count || ids[count-1] != id) ids[count++] = id;
    return ids[0 .. count];
}
void validateFiles(ref Request r)
{
    Map!bool names;
    foreach (ref b; r.blocks) foreach (path; b.scripts) names.entry(path);
    names.pathQuery(false);
    foreach (i,ref b; r.blocks)
    {
        errorRow = i+1;
        foreach (path; b.scripts)
            if (!*names.get(path)) invalidInput(join("Missing or noncanonical script ",path,"."));
    }
    errorRow = 0;
}
void validateInspection(Inspection[] files)
{
    if (!files.length) return;
    Map!bool paths;
    foreach (ref f; files) paths.entry(f.path);
    paths.pathQuery(true);
    foreach (i,ref f; files)
    {
        errorRow = i+1;
        if (*paths.get(f.path) || observe(f.path) != f.version_) changed(f.path);
    }
    errorRow = 0;
}
private struct PathUpdate
{
    string inspected;
    bool detached;
    Vec!ulong linked, rewritten;
}

private bool confirm(ref Index db, ref FileState state, ref PathUpdate update, Change[] submitted)
{
    Vec!ulong required, done;
    if (state.receiptVersion == update.inspected)
    {
        required.append(state.required);
        done.append(state.receipts);
    }
    required.append(db.owners(state.path));
    required.append(update.linked.items);
    auto affected = uniqueIds(required.items);
    auto confirmed = done.items;
    foreach (ref c; submitted)
        if (affected.containsId(c.number) && !confirmed.containsId(c.number)) done.add(c.number);
    if (done.length == confirmed.length) return false;
    state.receiptVersion = update.inspected;
    state.required = affected;
    state.receipts = uniqueIds(done.items);
    return true;
}

private bool revoke(ref FileState state, ulong[] rewritten)
{
    if (!state.receipts.length || !rewritten.length) return false;
    auto ids = uniqueIds(rewritten);
    size_t count;
    foreach (id; state.receipts)
        if (!ids.containsId(id)) state.receipts[count++] = id;
    if (count == state.receipts.length) return false;
    state.receipts = state.receipts[0 .. count];
    return true;
}

FileState[] receipts(ref Index db, Inspection[] inspected, Change[] submitted, Change[] changes)
{
    Map!PathUpdate paths;
    foreach (ref f; inspected) paths.entry(f.path).inspected = f.version_;
    foreach (ref c; changes)
    {
        if (c.number < db.nextId)
        {
            foreach (path; db.record(c.number).preview.paths)
            {
                if (c.deleted || !c.block.scripts.has(path)) paths.entry(path).detached = true;
            }
        }
        foreach (path; c.block.scripts)
        {
            paths.entry(path).linked.add(c.number);
            paths.entry(path).rewritten.add(c.number);
        }
    }

    Vec!FileState saved;
    foreach (ref e; paths.slots)
    {
        if (!e.key.length) continue;
        auto state = db.fileState(e.key);
        auto update = &e.value;
        auto version_ = update.inspected;
        if (state.absent && !state.refreshing && !state.receiptVersion.length &&
            update.linked.length && !db.owners(e.key).length)
        {
            state.receiptVersion = version_.length ? version_ : observe(e.key);
            if (state.receiptVersion == "deleted") changed(e.key);
            state.pending = true;
            saved.add(state);
            continue;
        }
        if (version_.length)
        {
            if (!state.refreshing && (state.absent ? state.receiptVersion == version_ :
                !differs(state.version_,version_))) continue;
            if (confirm(db,state,*update,submitted)) saved.add(state);
        }
        else
        {
            if (update.detached && (state.refreshing ||
                (!state.absent && differs(state.version_,observe(e.key))))) changed(e.key);
            if (revoke(state,update.rewritten.items)) saved.add(state);
        }
    }
    return saved.items;
}
size_t reviewFiles(ref Index db, Inspection[] inspected)
{
    auto paths = worktree();
    validateInspection(inspected);
    Vec!FileState files;
    foreach (i,ref f; inspected)
    {
        errorRow = i+1;
        auto state = db.fileState(f.path);
        auto ids = db.owners(f.path);
        if (f.version_ == "deleted" && (ids.length || (!state.version_.length && !state.pending))) changed(f.path);
        if (state.version_ == f.version_ && !state.receiptVersion.length) continue;
        if (state.absent && !state.refreshing)
        {
            if (ids.length && state.receiptVersion != f.version_) changed(f.path);
        }
        else if (state.needsReview(f.version_))
        {
            foreach (id; ids)
                if (state.receiptVersion != f.version_ || !state.receipts.containsId(id)) changed(f.path);
            if (state.receiptVersion == f.version_)
                foreach (id; state.required) if (!state.receipts.containsId(id)) changed(f.path);
        }
        auto info = paths.get(f.path);
        if (info && info.conflict) changed(f.path);
        files.add(FileState(f.path,f.version_,null,info && info.dirty,true));
    }
    errorRow = 0;
    if (files.length)
    {
        db.ready = false;
        Publication tx;
        tx.begin(db);
        tx.append(null,files.items);
        tx.finish(db);
    }
    return files.length;
}
void checkpoint(ref Index db)
{
    Scan scan;
    scan.collect(db,false,true);
    if (db.ready && !scan.baseline.length && db.head == scan.head) return;
    db.ready = true;
    db.head = scan.head;
    Publication tx;
    tx.begin(db);
    tx.append(null,scan.baseline.items);
    if (currentHead() != db.head) changed("HEAD");
    tx.finish(db);
}
