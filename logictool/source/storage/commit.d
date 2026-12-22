module storage.commit;
import memory;
import platform.os;
import storage.format;
import storage.records;
import index.postings;

struct Publication
{
    Handle file, destination;
    ulong stagedAt;
    ulong position;
    string temporary;
    Vec!Segment segments;
    void begin(ref Index db, bool replace = false)
    {
        if (replace || !db.file)
        {
            directory(local(".logictool"));
            temporary = staging("new.bin");
            file = openFile(temporary,true,true);
            auto zeros = alloc!char(headerSize);
            zeros[] = 0;
            write(file,cast(string)zeros);
            position = headerSize;
        }
        else
        {
            file = db.file;
            position = db.size;
            segments.append(db.segments);
            seek(file,position);
            import storage.compact : maintain;
            maintain(this,db);
        }
    }
    void stageRuns()
    {
        destination = file;
        stagedAt = position;
        file = openFile(staging("runs.bin"),true,true);
    }
    private void copyRuns()
    {
        seek(file,0);
        auto buffer = alloc!char(MiB);
        ulong remaining = position-stagedAt;
        while (remaining)
        {
            uint n = read(file,buffer);
            if (!n || n > remaining) fail("IO_ERROR","Incomplete staged segment.");
            write(destination,cast(string)buffer[0 .. n]);
            remaining -= n;
        }
        close(file);
        file = destination;
    }
    void appendBatch(Change[] changes, FileState[] files)
    {
        size_t start;
        RunBudget budget;
        foreach (i,ref c; changes)
        {
            if (budget.full)
            {
                if (!start) stageRuns();
                append(changes[start .. i]);
                start = i;
                budget = RunBudget.init;
            }
            budget.include(c);
        }
        append(changes[start .. $],files);
    }
    void append(Change[] changes, FileState[] files = null, uint level = 0)
    {
        if (!changes.length && !files.length) return;
        segments.reserve(segments.length+1);
        auto mark = used;
        Builder builder;
        builder.begin(position);
        builder.blocks(changes);
        builder.postings(changes);
        builder.files(files);
        auto data = builder.data.str;
        Buffer crc;
        for (size_t i; i < data.length; i += pageSize)
            crc.integer(crc32(data[i .. i+pageSize < data.length ? i+pageSize : data.length]));
        write(file,data);
        write(file,crc.str);
        segments.add(Segment(position,data.length,level));
        position += data.length+crc.length;
        used = mark;
    }
    void finish(ref Index db, bool advance = true)
    {
        if (db.generation == ulong.max || db.revision == ulong.max) corrupt();
        if (destination) copyRuns();
        db.generation++;
        if (advance) db.revision++;
        Buffer manifest;
        manifest.integer(db.ready);
        manifest.integer(db.nextId,8);
        manifest.integer(db.count,8);
        manifest.field(db.head);
        manifest.integer(segments.length);
        foreach (ref s; segments.items)
        {
            manifest.integer(s.start,8);
            manifest.integer(s.length,8);
            manifest.integer(s.level);
        }
        write(file,manifest.str);
        flush(file);
        Buffer slot;
        slot.add(magic);
        slot.integer(formatVersion);
        slot.integer(0);
        slot.integer(db.generation,8);
        slot.integer(db.revision,8);
        db.size = position + manifest.length;
        slot.integer(db.size,8);
        slot.integer(position,8);
        slot.integer(manifest.length,8);
        slot.integer(crc32(manifest.str));
        while (slot.length < pageSize) slot.put(0);
        slot.patch(12,slotChecksum(slot.str));
        seek(file,temporary.length ? 0 : (1-db.slot)*pageSize);
        write(file,slot.str);
        flush(file);
        if (temporary.length)
        {
            Index check;
            check.file = file;
            check.parse();
            foreach (ref s; check.segments) s.check(s.start,s.length);
            UnmapViewOfFile(views.data[--views.length]);
            close(file);
            publish(temporary,indexPath());
        }
    }
}
void initialize(ref Index db)
{
    if (db.file) return;
    Publication tx;
    tx.begin(db);
    tx.finish(db);
}
