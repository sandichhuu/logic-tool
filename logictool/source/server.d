module server;
import memory;
import json;
import platform.os;
import cli;
import commands;
import platform.raster;

private __gshared string[] options;
private __gshared string input;
private __gshared bool oversize;

extern(Windows) private void process(void*)
{
    if (!serving && (options.length == 0 || options.length == 1 && (options[0] == "--help" || options[0] == "help")))
    {
        print("Usage: logictool <command> [options] [--root <project>] [--json]\n"
            ~ "  status | init | init-skills | changes [--full] | checkpoint --if-revision N\n"
            ~ "  upsert --file <jsonl|-> | lint --file <jsonl|-> | review --file <jsonl|-> --if-revision N\n"
            ~ "  search <query> [--feature <name>] [--path <script>] [--select <fields>]\n"
            ~ "  show <id> | show --ids <id,...> | related <path>\n"
            ~ "  show <id> --start-line <N> [--line-count <N>] [--script <path>]\n"
            ~ "  rename <from> <to> [--scope block|namespace] [--feature <name>] --if-revision N\n"
            ~ "  remove <id> | compact | debug [--feature <name>] [--id <id>] | serve --stdio\n"
            ~ "Use --limit N and --cursor TOKEN to page through changes, search and related.\n"
            ~ "Use --inspected <jsonl|-> and --if-revision N to refresh changed scripts.\n");
        SwitchToFiber(supervisor);
    }
    if (oversize) tooLarge();
    Request req = serving ? api(input) : commandLine(options);
    if (req.method.length)
    {
        Buffer response;
        if (serving) { response.add("{\"id\":"); response.add(requestId); response.add(",\"result\":"); }
        dispatch(req, response);
        if (serving) response.put('}');
        response.put('\n');
        print(response.str);
    }
    SwitchToFiber(supervisor);
}
private int execute()
{
    requestId = errorCode = errorMessage = gitPath = null;
    errorRow = 0;
    auto fiber = CreateFiber(0, &process, null);
    if (!fiber) return 5;
    requestActive = true;
    SwitchToFiber(fiber);
    requestActive = false;
    DeleteFiber(fiber);
    releaseCanvas();
    cleanup();
    if (!errorCode.length) return 0;
    Buffer b;
    if (serving || jsonMode)
    {
        b.put('{');
        if (serving) { b.add("\"id\":"); b.add(requestId.length ? requestId : "null"); b.put(','); }
        b.add("\"error\":{\"code\":"); b.quoted(errorCode);
        b.add(",\"message\":"); b.quoted(errorMessage);
        if (errorRow)
        {
            b.add(serving ? ",\"index\":" : ",\"line\":");
            b.num(serving ? errorRow-1 : errorRow);
        }
        b.add("}}\n");
        print(b.str);
    }
    else
    {
        b.add(errorCode);
        if (errorRow) { b.add(" at line "); b.num(errorRow); }
        b.add(": "); b.add(errorMessage); b.put('\n');
        print(b.str, true);
    }
    return exitCode(errorCode);
}
int run(string[] args)
{
    options = args;
    int code = execute();
    if (code || !serving) return code;
    auto chunk = alloc!char(65536);
    auto mark = used;
    Buffer line;
    while (true)
    {
        uint n;
        if (!ReadFile(GetStdHandle(-10),chunk.ptr,cast(uint)chunk.length,&n,null) && GetLastError() != 109) return 5;
        foreach (c; chunk[0 .. n])
        {
            if (c != '\n')
            {
                if (line.length >= maxBatch + 65536) oversize = true;
                else line.put(c);
                continue;
            }
            input = line.str;
            execute();
            oversize = false;
            resetMemory(mark);
            line = Buffer.init;
        }
        if (!n)
        {
            if (line.length) { input = line.str; execute(); }
            return 0;
        }
    }
}
