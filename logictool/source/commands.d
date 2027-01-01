module commands;
import cli;
import memory;
import platform.os;
import storage.commit;
import storage.format;
import storage.write;
import storage.compact;
import git;
import scan;
import review;
import index.search;
import json;
import graph;

void dispatch(ref Request r, ref Buffer result)
{
    if (r.method == "update")
    {
        import platform.update;
        startUpdate();
        result.add("{\"updateStarted\":true}");
        return;
    }
    if (r.method == "lint")
    {
        import index.lint;
        lint(r.blocks,result);
        return;
    }
    if (r.method == "init") discover();
    if (r.writer) lockWriter();
    auto db = openIndex(r.writer);
    if (!db.file && r.method != "status" && r.method != "init" && r.method != "init-skills")
        fail("INDEX_MISSING","Run init before using this command.");
    if (r.conditional && r.expected != db.revision)
        fail("REVISION_CONFLICT",join("Expected revision ",decimal(r.expected),", found ",decimal(db.revision),"."));
    Buffer fields;
    switch (r.method)
    {
        case "init-skills":
            import skills;
            initSkills(fields);
            break;
        case "init", "status", "checkpoint":
            if (r.method == "init") initialize(db);
            if (r.method == "checkpoint") checkpoint(db);
            fields.add(",\"state\":"); fields.quoted(db.state);
            fields.add(",\"blockCount\":"); fields.num(db.count);
            fields.add(",\"formatVersion\":"); fields.num(formatVersion);
            break;
        case "debug": graph.graph(db,r,fields); break;
        case "compact": compact(db,fields); break;
        case "changes": changes(db,r,fields); break;
        case "search", "related": search(db,r,fields); break;
        case "show": show(db,r,fields); break;
        case "upsert", "remove":
            auto counts = update(db,r);
            if (r.method == "remove") fields.add(",\"removed\":1");
            else
            {
                fields.add(",\"inserted\":"); fields.num(counts.inserted);
                fields.add(",\"updated\":"); fields.num(counts.updated);
                fields.add(",\"unchanged\":"); fields.num(counts.unchanged);
            }
            break;
        case "review":
            fields.add(",\"reviewed\":"); fields.num(reviewFiles(db,r.inspected));
            break;
        case "rename":
            fields.add(",\"renamed\":"); fields.num(rename(db,r));
            break;
        default: invalidInput("Unknown command.");
    }
    result.add("{\"revision\":"); result.num(db.revision);
    result.add(fields.str); result.put('}');
}
